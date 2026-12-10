import Foundation
import CryptoKit
import UnlockKit
import UserNotifications
import LocalAuthentication
import os
import UIKit

struct PendingApproval: Identifiable {
    var id: Data { envelope.signature }
    var mac: PairedMac
    var challenge: Challenge
    var envelope: Envelope
}

struct PairingFlow {
    enum Stage { case waitingForMac, done, failed }
    var qr: PairingQR
    var code: String
    var stage = Stage.waitingForMac
    var message: String?
}

@MainActor @Observable final class PhoneModel: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
    private(set) var macs = PairedMac.load()
    private(set) var pending: PendingApproval?
    private(set) var pairing: PairingFlow?
    private(set) var status = "Starting"
    var error: String?
    private(set) var rssi: Int?
    private(set) var connected = false
    private(set) var macStates: [UUID: MacState] = [:]   // newest state per Mac; empty while disconnected
    private(set) var faceIDAt: Date? = UserDefaults.standard.object(forKey: "faceIDAt") as? Date
    /// Seconds a Face ID stays good for further approvals (Settings: Instant, 15 s, 30 s, 1, 5 or 10 min). See D25.
    var faceIDReuse = UserDefaults.standard.integer(forKey: "faceIDReuse") {
        didSet { UserDefaults.standard.set(faceIDReuse, forKey: "faceIDReuse") }
    }
    private var smoother = RSSISmoother()
    private var unlockTapped: (mac: UUID, at: Date)?   // set by the in-app Unlock button so its challenge is approved without a second tap

    private let log = Logger(subsystem: "com.macunlock", category: "phone")
    private let ble = BLECentral()
    private let deviceID = PhoneKeys.deviceID
    private static let category = "UNLOCK_REQUEST"

    override init() {
        super.init()
        ble.onMessage = { [weak self] in self?.receive($0) }
        ble.onChange = { [weak self] in
            guard let self else { return }
            status = ble.stateText
            connected = ble.connectedCount > 0
            if ble.connectedCount == 0 { smoother.reset(); rssi = nil; macStates = [:] }
        }
        ble.onRSSI = { [weak self] in self?.sendPresence(rawRSSI: $0) }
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
        case .macState: handleMacState(env)
        default: break   // phones only act on Mac-signed challenges and pairing responses
        }
    }

    private func handleChallenge(_ env: Envelope) {
        for mac in macs {
            guard let key = try? P256.Signing.PublicKey(rawRepresentation: mac.macKey),
                  let c = try? Verify.challenge(env, macKey: key, macID: mac.id, deviceID: deviceID) else { continue }
            if c.action == .dismiss {
                if pending?.mac.id == mac.id { pending = nil }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["unlock"])
                return
            }
            guard c.action == .unlock else { return }
            pending = PendingApproval(mac: mac, challenge: c, envelope: env)
            if let t = unlockTapped, t.mac == mac.id, Date().timeIntervalSince(t.at) < 30,
               UIApplication.shared.applicationState == .active {
                unlockTapped = nil
                Task { await approve() }
            } else { notify(mac: mac, envelope: env) }
            return
        }
    }

    private func handleMacState(_ env: Envelope) {
        for mac in macs {
            guard let key = try? P256.Signing.PublicKey(rawRepresentation: mac.macKey),
                  let s = try? Verify.macState(env, macKey: key, macID: mac.id, deviceID: deviceID) else { continue }
            if let old = macStates[mac.id], old.issuedAt >= s.issuedAt { return }   // replayed or out of order
            macStates[mac.id] = s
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

    // Completion-handler versions on purpose: with the async ones iOS finishes the call off the main thread
    // and UIKit crashes ("Call must be made on main thread").
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([])
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let action = r.actionIdentifier
        let b64 = r.notification.request.content.userInfo["env"] as? String
        done()
        Task { @MainActor in self.handleResponse(action: action, b64: b64) }
    }

    private func handleResponse(action: String, b64: String?) {
        guard let b64, let d = Data(base64Encoded: b64), let env = try? Envelope.decode(d) else { return }
        if action == "deny" { pending = nil; return }
        handleChallenge(env)   // re-verifies signature, parties and expiry before showing anything
        guard action == "approve" || action == UNNotificationDefaultActionIdentifier else { return }
        Task {
            // The tap arrives before the app is foreground; Face ID is refused until it is.
            for _ in 0..<50 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
            await approve()
        }
    }

    // MARK: Actions

    func approve() async {
        guard let p = pending else { return }
        error = nil   // each new attempt replaces the last error
        guard Date() < p.challenge.expiresAt else { pending = nil; error = "That request expired."; return }
        do {
            let a = Approval(macID: p.mac.id, deviceID: deviceID, challengeDigest: Challenge.digest(of: p.envelope), approved: true)
            let key = try await PhoneKeys.approvalAfterFaceID(reason: "Unlock \(p.mac.name)", reuseWithin: TimeInterval(faceIDReuse))
            let env = try await Task.detached { try Envelope.seal(a, signer: key) }.value   // Face ID prompt happens here
            pending = nil
            markFaceID()
            try send(env)
        } catch { self.error = "Approval failed: \(error)" }
    }

    func deny() { pending = nil }

    // MARK: Presence (Milestone 2)

    private func markFaceID() {
        faceIDAt = Date()
        UserDefaults.standard.set(faceIDAt, forKey: "faceIDAt")
    }

    /// Lets the user refresh the Face ID time that auto-unlock on the Mac relies on.
    func verifyFaceID() async {
        error = nil
        let ctx = LAContext()
        do {
            if try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Allow auto-unlock on your Mac for a while") {
                markFaceID()
            }
        } catch { self.error = "Face ID: \(error.localizedDescription)" }
    }

    /// Smooths the reading and sends a signed report to each paired Mac. If the phone is locked the presence key
    /// can't sign, so nothing is sent: failure is safe (the Mac just sees no readings).
    /// shortcut: one RSSI for all Macs, correct only with a single connected Mac; key readings per peripheral if you pair several.
    private func sendPresence(rawRSSI: Int) {
        rssi = Int(smoother.add(Double(rawRSSI)).rounded())
        guard let rssi, let key = try? PhoneKeys.presence() else { return }
        for mac in macs {
            let report = PresenceReport.make(macID: mac.id, deviceID: deviceID, rssi: rssi, faceIDAt: faceIDAt)
            if let env = try? Envelope.seal(report, signer: key) { try? send(env) }
        }
    }


    func lock(_ mac: PairedMac) {
        error = nil
        do { try send(Envelope.seal(LockCommand.make(macID: mac.id, deviceID: deviceID), signer: PhoneKeys.presence())) }
        catch { self.error = "\(error)" }
    }

    func requestUnlock(_ mac: PairedMac) {
        error = nil
        unlockTapped = (mac.id, Date())
        do { try send(Envelope.seal(UnlockRequest.make(macID: mac.id, deviceID: deviceID), signer: PhoneKeys.presence())) }
        catch { self.error = "\(error)" }
    }

    private func send(_ env: Envelope) throws {
        guard ble.send(try env.encoded()) else { throw KeyError(description: "Not connected to a Mac (\(ble.stateText)).") }
    }

    func remove(_ mac: PairedMac) {
        macs.removeAll { $0.id == mac.id }
        try? PairedMac.save(macs)
    }

    // MARK: Pairing

    func beginPairing(scanned: String) {
        error = nil
        do {
            let qr = try PairingQR.decode(scanned)
            try PhoneKeys.createIfNeeded()
            let code = Pairing.confirmationCode(macKey: try P256.Signing.PublicKey(rawRepresentation: qr.macKey),
                                                approvalKey: try PhoneKeys.approval(reason: "Pair").publicKey,
                                                presenceKey: try PhoneKeys.presence().publicKey, token: qr.token)
            pairing = PairingFlow(qr: qr, code: code)
            sendPairingRequest()
        } catch { self.error = "Pairing failed: \(error)" }
    }

    /// Sent right after the scan so the Mac can show its code; the user compares the codes on the Mac.
    private func sendPairingRequest() {
        guard var f = pairing else { return }
        do {
            let env = try Pairing.makeRequest(macID: f.qr.macID, deviceID: deviceID, token: f.qr.token,
                                              approval: try PhoneKeys.approval(reason: "Pair"), presence: try PhoneKeys.presence(),
                                              deviceName: UIDevice.current.name)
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
            do { try PairedMac.save(macs) } catch { self.error = "Couldn't save the pairing: \(error)" }
            f.stage = .done
        } else { f.stage = .failed; f.message = "The Mac cancelled pairing." }
        pairing = f
    }

    func endPairing() { pairing = nil }
}
