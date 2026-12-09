import Foundation
import CryptoKit
import UnlockKit
import os

/// What the pairing window shows.
struct PairingSession {
    enum Stage { case waitingForPhone, confirmCode, password }
    var qr: PairingQR
    var stage = Stage.waitingForPhone
    var request: PairingRequest?
    var code: String?
    var error: String?
}

/// Glues Bluetooth, lock detection, verification and unlocking together.
/// Failure is safe: on any error it logs and does nothing, so normal password entry keeps working.
@MainActor @Observable final class Agent {
    let audit = AuditLog()
    private(set) var devices: [PairedDevice] = []
    private(set) var status = "Starting"
    private(set) var pairing: PairingSession?
    private(set) var lockedOut = false
    private(set) var startupError: String?

    private let log = Logger(subsystem: "com.macunlock", category: "agent")
    private let store = DeviceStore()
    private let ble = BLEPeripheral()
    private let monitor = LockMonitor()
    private var identity: MacIdentity?
    private var replay = ReplayGuard()
    private var pending: [Data: (device: UUID, envelope: Envelope)] = [:]   // challenge digest -> issued challenge
    private var failures: [Date] = []

    init() {
        devices = store.load()
        do { identity = try MacIdentity.loadOrCreate() } catch {
            startupError = "Identity key failed: \(error)"; log.error("\(error)"); status = "Error"; return
        }
        monitor.onLocked = { [weak self] in self?.screenLocked() }
        monitor.onWake = { [weak self] in self?.issueChallengesIfLocked() }
        monitor.onUnlocked = { [weak self] in self?.screenUnlocked() }
        ble.onMessage = { [weak self] data in self?.receive(data) }
        ble.onSubscribe = { [weak self] in self?.issueChallengesIfLocked() }
        ble.onStateChange = { [weak self] in self?.refreshStatus() }
        ble.start()
        refreshStatus()
    }

    private func refreshStatus() {
        status = lockedOut ? "Locked out after repeated failures" :
            ble.subscriberCount > 0 ? "Phone connected" : ble.stateText
    }

    // MARK: Lock events

    private func screenLocked() { audit.record("Screen locked"); issueChallengesIfLocked() }

    private func screenUnlocked() {
        pending.removeAll()
        if lockedOut { lockedOut = false; failures.removeAll(); audit.record("Manual login: challenges re-enabled"); refreshStatus() }
    }

    private func issueChallengesIfLocked() {
        guard LockMonitor.isLocked else { return }
        for d in devices { issueChallenge(for: d.id) }
    }

    private func issueChallenge(for deviceID: UUID) {
        guard let identity, !lockedOut, ble.subscriberCount > 0 else { return }
        let now = Date()
        pending = pending.filter { ($0.value.envelope.expiryHint ?? .distantPast) > now }
        if pending.values.contains(where: { $0.device == deviceID }) { return }   // one live challenge per phone
        do {
            let env = try Envelope.seal(Challenge.make(macID: identity.id, deviceID: deviceID, action: .unlock),
                                        signer: identity.key)
            pending[Challenge.digest(of: env)] = (deviceID, env)
            ble.send(try env.encoded())
            audit.record("Unlock challenge sent to \(name(of: deviceID))")
        } catch { log.error("issue challenge: \(error)") }
    }

    private func name(of id: UUID) -> String { devices.first { $0.id == id }?.name ?? "unknown device" }

    // MARK: Incoming messages

    private func receive(_ data: Data) {
        do {
            let env = try Envelope.decode(data)
            switch env.type {
            case .pairingRequest: try handlePairingRequest(env)
            case .approval: try handleApproval(env)
            case .lockCommand: try handleLock(env)
            case .unlockRequest: try handleUnlockRequest(env)
            case .challenge, .pairingResponse: throw UnlockError.wrongMessageType
            }
        } catch { fail("Rejected message: \(error)") }
    }

    private func device(for env: Envelope) throws -> PairedDevice {
        guard let id = env.unverifiedHints()?.deviceID, let d = devices.first(where: { $0.id == id })
        else { throw UnlockError.unexpectedParty }
        return d
    }

    private func key(_ raw: Data) throws -> P256.Signing.PublicKey { try P256.Signing.PublicKey(rawRepresentation: raw) }

    private func handleApproval(_ env: Envelope) throws {
        guard let identity, let digest = env.unverifiedHints()?.challengeDigest, let entry = pending[digest]
        else { throw UnlockError.digestMismatch }
        let dev = try device(for: env)
        pending[digest] = nil   // single use, whatever happens next
        let a = try Verify.approval(env, issued: entry.envelope, macKey: identity.key.publicKey,
                                    phoneApprovalKey: try key(dev.approvalKey), guard: &replay)
        guard a.approved else { audit.record("Unlock denied on \(dev.name)"); return }
        Task {
            do { try await ScreenController.unlock(); audit.record("Unlocked by \(dev.name)") }
            catch { fail("Unlock failed: \(error)") }
        }
    }

    private func handleLock(_ env: Envelope) throws {
        guard let identity else { return }
        let dev = try device(for: env)
        _ = try Verify.lockCommand(env, macID: identity.id, deviceID: dev.id,
                                   phonePresenceKey: try key(dev.presenceKey), guard: &replay)
        audit.record("Locked by \(dev.name)")
        ScreenController.lock()
    }

    private func handleUnlockRequest(_ env: Envelope) throws {
        guard let identity else { return }
        let dev = try device(for: env)
        _ = try Verify.unlockRequest(env, macID: identity.id, deviceID: dev.id,
                                     phonePresenceKey: try key(dev.presenceKey), guard: &replay)
        audit.record("Unlock requested from \(dev.name)")
        ScreenController.wakeDisplay()
        issueChallengesIfLocked()
    }

    /// After 5 failures in 5 minutes, stop issuing challenges until the next manual login.
    private func fail(_ text: String) {
        audit.record(text)
        let now = Date()
        failures = failures.filter { now.timeIntervalSince($0) < 300 } + [now]
        if failures.count >= 5 && !lockedOut { lockedOut = true; pending.removeAll(); audit.record("Too many failures: challenges disabled") }
        refreshStatus()
    }

    // MARK: Pairing

    func startPairing() {
        guard let identity else { return }
        let qr = PairingQR(macID: identity.id, macName: identity.name,
                           macKey: identity.key.publicKey.rawRepresentation, token: randomNonce())
        pairing = PairingSession(qr: qr)   // shortcut: token has no timer, it ends on confirm/cancel; add expiry before sharing
    }

    func cancelPairing() {
        if let p = pairing, let r = p.request { sendPairingResponse(accepted: false, deviceID: r.deviceID) }
        pairing = nil
    }

    private func handlePairingRequest(_ env: Envelope) throws {
        guard var p = pairing, p.stage == .waitingForPhone, let identity else { throw UnlockError.unexpectedParty }
        let r = try Pairing.verifyRequest(env, macID: identity.id, token: p.qr.token)
        p.request = r
        p.code = Pairing.confirmationCode(macKey: identity.key.publicKey, approvalKey: try key(r.approvalKey),
                                          presenceKey: try key(r.presenceKey), token: p.qr.token)
        p.stage = .confirmCode
        pairing = p
    }

    func codeMatches() { pairing?.stage = .password }

    func submitPassword(_ password: String, deviceName: String) {
        guard var p = pairing, let r = p.request else { return }
        guard PasswordStore.verify(password) else { pairing?.error = "That password is wrong."; return }
        do {
            try PasswordStore.save(password)
            devices.removeAll { $0.id == r.deviceID }
            devices.append(PairedDevice(id: r.deviceID, name: deviceName, approvalKey: r.approvalKey, presenceKey: r.presenceKey))
            try store.save(devices)
            sendPairingResponse(accepted: true, deviceID: r.deviceID)
            audit.record("Paired with \(deviceName)")
            p.stage = .waitingForPhone
            pairing = nil   // token discarded
        } catch { pairing?.error = "Could not save: \(error)" }
    }

    private func sendPairingResponse(accepted: Bool, deviceID: UUID) {
        guard let identity,
              let env = try? Envelope.seal(PairingResponse(macID: identity.id, deviceID: deviceID, accepted: accepted),
                                           signer: identity.key),
              let data = try? env.encoded() else { return }
        ble.send(data)
    }

    func remove(_ device: PairedDevice) {
        devices.removeAll { $0.id == device.id }
        try? store.save(devices)
        audit.record("Removed \(device.name)")
    }
}

private extension Envelope {
    /// UNVERIFIED expiry hint, used only to drop our own old challenges from `pending`.
    var expiryHint: Date? {
        struct H: Decodable { var expiresAt: Date }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return (try? d.decode(H.self, from: payload))?.expiresAt
    }
}
