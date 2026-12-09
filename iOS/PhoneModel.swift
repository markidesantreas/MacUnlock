import Foundation
import CryptoKit
import UnlockKit
import UserNotifications
import os

struct PendingApproval: Identifiable {
    var id: Data { envelope.signature }
    var mac: PairedMac
    var challenge: Challenge
    var envelope: Envelope
}

struct PairingFlow {
    enum Stage { case confirmCode, waitingForMac, done, failed }
    var qr: PairingQR
    var code: String
    var stage = Stage.confirmCode
    var message: String?
}

@MainActor @Observable final class PhoneModel: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
    private(set) var macs = PairedMac.load()
    private(set) var pending: PendingApproval?
    private(set) var pairing: PairingFlow?
    private(set) var status = "Starting"
    var error: String?

    private let log = Logger(subsystem: "com.macunlock", category: "phone")
    private let ble = BLECentral()
    private let deviceID = PhoneKeys.deviceID
    private static let category = "UNLOCK_REQUEST"

    override init() {
        super.init()
        ble.onMessage = { [weak self] in self?.receive($0) }
        ble.onChange = { [weak self] in self?.status = self?.ble.stateText ?? "" }
        ble.start()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.category,
            actions: [UNNotificationAction(identifier: "approve", title: "Approve", options: [.foreground, .authenticationRequired]),
                      UNNotificationAction(identifier: "deny", title: "Deny", options: [.destructive])],
            intentIdentifiers: [])])
        center.requestAuthorization(options: [.alert, .sound, .timeSensitive]) { _, _ in }
    }

    // MARK: Incoming

    private func receive(_ data: Data) {
        guard let env = try? Envelope.decode(data) else { return }
        switch env.type {
        case .challenge: handleChallenge(env)
        case .pairingResponse: handlePairingResponse(env)
        default: break   // phones only act on Mac-signed challenges and pairing responses
        }
    }

    private func handleChallenge(_ env: Envelope) {
        for mac in macs {
            guard let key = try? P256.Signing.PublicKey(rawRepresentation: mac.macKey),
                  let c = try? Verify.challenge(env, macKey: key, macID: mac.id, deviceID: deviceID) else { continue }
            guard c.action == .unlock else { return }
            pending = PendingApproval(mac: mac, challenge: c, envelope: env)
            notify(mac: mac, envelope: env)
            return
        }
    }

    private func notify(mac: PairedMac, envelope: Envelope) {
        let content = UNMutableNotificationContent()
        content.title = "Unlock \(mac.name)?"
        content.body = "Approve with Face ID."
        content.categoryIdentifier = Self.category
        content.interruptionLevel = .timeSensitive
        if let data = try? envelope.encoded() { content.userInfo = ["env": data.base64EncodedString()] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "unlock", content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [] }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let action = r.actionIdentifier
        let b64 = r.notification.request.content.userInfo["env"] as? String
        await MainActor.run {
            guard let b64, let d = Data(base64Encoded: b64), let env = try? Envelope.decode(d) else { return }
            if action == "deny" { pending = nil; return }
            handleChallenge(env)   // re-verifies signature, parties and expiry before showing anything
            if action == "approve" || action == UNNotificationDefaultActionIdentifier { Task { await approve() } }
        }
    }

    // MARK: Actions

    func approve() async {
        guard let p = pending else { return }
        guard Date() < p.challenge.expiresAt else { pending = nil; error = "That request expired."; return }
        do {
            let a = Approval(macID: p.mac.id, deviceID: deviceID, challengeDigest: Challenge.digest(of: p.envelope), approved: true)
            let key = try PhoneKeys.approval(reason: "Unlock \(p.mac.name)")
            let env = try await Task.detached { try Envelope.seal(a, signer: key) }.value   // Face ID prompt happens here
            pending = nil
            try send(env)
        } catch { self.error = "Approval failed: \(error)" }
    }

    func deny() { pending = nil }

    func lock(_ mac: PairedMac) {
        do { try send(Envelope.seal(LockCommand.make(macID: mac.id, deviceID: deviceID), signer: PhoneKeys.presence())) }
        catch { self.error = "\(error)" }
    }

    func requestUnlock(_ mac: PairedMac) {
        do { try send(Envelope.seal(UnlockRequest.make(macID: mac.id, deviceID: deviceID), signer: PhoneKeys.presence())) }
        catch { self.error = "\(error)" }
    }

    private func send(_ env: Envelope) throws {
        guard ble.send(try env.encoded()) else { throw KeyError(description: "Not connected to a Mac.") }
    }

    func remove(_ mac: PairedMac) {
        macs.removeAll { $0.id == mac.id }
        try? PairedMac.save(macs)
    }

    // MARK: Pairing

    func beginPairing(scanned: String) {
        do {
            let qr = try PairingQR.decode(scanned)
            try PhoneKeys.createIfNeeded()
            let code = Pairing.confirmationCode(macKey: try P256.Signing.PublicKey(rawRepresentation: qr.macKey),
                                                approvalKey: try PhoneKeys.approval(reason: "Pair").publicKey,
                                                presenceKey: try PhoneKeys.presence().publicKey, token: qr.token)
            pairing = PairingFlow(qr: qr, code: code)
        } catch { self.error = "Pairing failed: \(error)" }
    }

    /// The user confirmed the codes match on both screens.
    func confirmPairing() {
        guard var f = pairing else { return }
        do {
            let env = try Pairing.makeRequest(macID: f.qr.macID, deviceID: deviceID, token: f.qr.token,
                                              approval: try PhoneKeys.approval(reason: "Pair"), presence: try PhoneKeys.presence())
            try send(env)
            f.stage = .waitingForMac
        } catch { f.stage = .failed; f.message = "\(error)" }
        pairing = f
    }

    private func handlePairingResponse(_ env: Envelope) {
        guard var f = pairing, f.stage == .waitingForMac,
              let key = try? P256.Signing.PublicKey(rawRepresentation: f.qr.macKey),
              let r = try? env.open(PairingResponse.self, signedBy: key),
              r.macID == f.qr.macID, r.deviceID == deviceID else { return }
        if r.accepted {
            macs.removeAll { $0.id == f.qr.macID }
            macs.append(PairedMac(id: f.qr.macID, name: f.qr.macName, macKey: f.qr.macKey))
            try? PairedMac.save(macs)
            f.stage = .done
        } else { f.stage = .failed; f.message = "The Mac cancelled pairing." }
        pairing = f
    }

    func endPairing() { pairing = nil }
}
