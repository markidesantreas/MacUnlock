import Foundation
import CryptoKit
import UnlockKit
import os
import IOKit.pwr_mgt

/// What the pairing window shows.
struct PairingSession {
    enum Stage { case waitingForPhone, confirmCode, password }
    var qr: PairingQR
    var stage = Stage.waitingForPhone
    var request: PairingRequest?
    var code: String?
    var error: String?
}

/// What the Garmin pairing window shows (D30).
struct WatchPairingSession {
    enum Stage { case waitingForWatch, confirmCode, password }
    var stage = Stage.waitingForWatch
    let mac = Watch.MacPairing()   // fresh key per attempt
    var watchID: UUID?
    var secret: Data?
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

    // Proximity (M2)
    let settings = Settings()
    private struct Reading { var rssi: Double; var faceIDAt: Date?; var at: Date }
    private var readings: [UUID: Reading] = [:]            // device -> latest verified report
    private var trackers: [UUID: ProximityTracker] = [:]
    private var authedCentrals: [UUID: UUID] = [:]         // Bluetooth connection -> device, set only by a valid signed message
    /// Bluetooth identities that once sent a valid signed message, so a phone that reconnects while locked still counts (D27).
    private var knownCentrals: [UUID: UUID] = (UserDefaults.standard.dictionary(forKey: "knownCentrals") as? [String: String] ?? [:])
        .reduce(into: [:]) { if let c = UUID(uuidString: $1.key), let d = UUID(uuidString: $1.value) { $0[c] = d } } {
        didSet { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: knownCentrals.map { ($0.key.uuidString, $0.value.uuidString) }), forKey: "knownCentrals") }
    }
    private var currentCentral: UUID?
    private var timer: Timer?
    private var autoUnlockArmedUntil = Date.distantPast
    private var holdAutoUnlock = false                     // phone-initiated lock: no auto-unlock until the phone leaves and returns
    private var stateSentAt: [UUID: Date] = [:]
    private var calSamples: [Double] = []
    private var collecting = false
    private(set) var calibration: Calibration?

    // Garmin watch (D30). Kept apart from `devices`: a watch is only connected while its app is open,
    // so it must not count for proximity, auto-lock or phone challenges.
    private(set) var watches: [PairedWatch] = []
    private(set) var watchPairing: WatchPairingSession?
    private let watchStore = WatchStore()
    private var watchPending: [UUID: Data] = [:]   // watchID -> issued challenge frame, single use
    private var watchFailures: [UUID: Int] = [:]    // bad proofs in a row
    /// Last unlock by typed password or phone approval. Memory only, so a restart clears it (D31).
    private(set) var lastPasswordUnlock: Date?
    /// Set just before the watch or auto-unlock types the password, so that unlock doesn't count as a password unlock.
    private var silentUnlockAt: Date?

    init() {
        devices = store.load()
        watches = watchStore.load()
        if !LockMonitor.isLocked { lastPasswordUnlock = Date() }   // started in an unlocked session: the user just logged in (D31)
        do { identity = try MacIdentity.loadOrCreate() } catch {
            startupError = "Identity key failed: \(error)"; log.error("\(error)"); status = "Error"; return
        }
        monitor.onLocked = { [weak self] in self?.screenLocked() }
        monitor.onWake = { [weak self] in self?.woke() }
        monitor.onUnlocked = { [weak self] in self?.screenUnlocked() }
        ble.onMessage = { [weak self] data, central in self?.currentCentral = central; self?.receive(data); self?.currentCentral = nil }
        ble.onDisconnect = { [weak self] central in self?.authedCentrals[central] = nil; self?.evaluate() }
        settings.onChange = { [weak self] in self?.updateTimer(); self?.updateKeepAwake(); self?.evaluate() }
        updateKeepAwake()
        updateTimer()
        ble.onSubscribe = { [weak self] central in self?.subscribed(central) }
        ble.onStateChange = { [weak self] in self?.refreshStatus() }
        ble.onWatchMessage = { [weak self] frame in self?.receiveWatch(frame) }
        ble.keepAdvertising = !watches.isEmpty
        ble.start()
        refreshStatus()
    }

    private func refreshStatus() {
        status = lockedOut ? "Locked out after repeated failures" :
            ble.subscriberCount > 0 ? "Phone connected" : ble.stateText
    }

    // MARK: Lock events

    private func screenLocked() { audit.record("Screen locked"); sendState(); if !holdAutoUnlock { issueChallengesIfLocked() } }

    /// Tells each authenticated phone whether the screen is locked (display only, see MacState).
    private func sendState(to only: UUID? = nil) {
        guard let identity else { return }
        let locked = LockMonitor.isLocked
        for d in only.map({ [$0] }) ?? Array(Set(authedCentrals.values)) {
            stateSentAt[d] = Date()
            if let env = try? Envelope.seal(MacState.make(macID: identity.id, deviceID: d, locked: locked), signer: identity.key),
               let data = try? env.encoded() { ble.send(data) }
        }
    }

    private func screenUnlocked() {
        // Unlocked some other way (typed password): tell phones holding a live request to drop it.
        let now = Date()
        let open = Set(pending.values.filter { ($0.envelope.expiryHint ?? .distantPast) > now }.map { $0.device })
        if let identity {
            for d in open {
                if let env = try? Envelope.seal(Challenge.make(macID: identity.id, deviceID: d, action: .dismiss), signer: identity.key),
                   let data = try? env.encoded() { ble.send(data) }
            }
        }
        pending.removeAll()
        sendState()
        let byPassword = Date().timeIntervalSince(silentUnlockAt ?? .distantPast) > 15
        silentUnlockAt = nil
        guard byPassword else { return }
        lastPasswordUnlock = Date(); watchFailures.removeAll()
        if lockedOut { lockedOut = false; failures.removeAll(); audit.record("Manual login: challenges re-enabled"); refreshStatus() }
    }

    // MARK: Proximity

    private var awakeAssertion: IOPMAssertionID = 0

    /// While the Mac sleeps the agent and Bluetooth stop, so the phone can't reach it until someone touches the Mac.
    private func updateKeepAwake() {
        if settings.keepAwake, awakeAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "MacUnlock: stay reachable by your phone" as CFString, &awakeAssertion)
        } else if !settings.keepAwake, awakeAssertion != 0 {
            IOPMAssertionRelease(awakeAssertion); awakeAssertion = 0
        }
    }

    private func updateTimer() {
        timer?.invalidate(); timer = nil
        guard settings.autoLockEnabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        timer?.tolerance = 0.5   // lets macOS batch the wake-ups
    }

    private func freshRSSI(_ id: UUID) -> Double? {
        guard let r = readings[id], Date().timeIntervalSince(r.at) <= 12 else { return nil }
        return r.rssi
    }

    /// Feeds the facts into each phone's tracker, then acts: approach -> wake and prompt, away long enough -> lock.
    private func evaluate() {
        let now = Date(), cfg = settings.config
        var approached = false
        for d in devices {
            var t = trackers[d.id] ?? ProximityTracker()
            if t.update(connected: authedCentrals.values.contains(d.id), rssi: freshRSSI(d.id), config: cfg, now: now) { approached = true }
            if t.state == .away { holdAutoUnlock = false }
            if trackers[d.id] != t { trackers[d.id] = t }   // only real changes, so the menu isn't redrawn every tick
        }
        let all = devices.compactMap { trackers[$0.id] }
        if approached { phoneApproached() }
        // Cheap checks first: isLocked is a call to the window server.
        if settings.autoLockEnabled, !all.isEmpty, all.count == devices.count,
           all.allSatisfy({ $0.shouldLock(config: cfg, now: now) }), !LockMonitor.isLocked {
            audit.record("Auto-lock: phone away for \(settings.lockDelay.label)")
            ScreenController.lock()
            for d in devices { trackers[d.id]?.didLock() }
        }
    }

    private func phoneApproached() {
        guard LockMonitor.isLocked else { return }
        audit.record("Phone approached")
        ScreenController.wakeDisplay()
        autoUnlockArmedUntil = Date().addingTimeInterval(15)
        if !tryAutoUnlock() { issueChallengesIfLocked() }
    }

    private func woke() {
        guard LockMonitor.isLocked else { return }
        autoUnlockArmedUntil = Date().addingTimeInterval(15)
        if !tryAutoUnlock() { issueChallengesIfLocked() }
    }

    /// Opt-in. Every guardrail must hold: setting on, armed by a wake/approach in the last 15 s, screen locked,
    /// not locked out, not held after a phone-initiated lock, and a fresh signed report that is near with recent Face ID.
    @discardableResult private func tryAutoUnlock() -> Bool {
        let now = Date(), cfg = settings.config
        guard settings.autoUnlockEnabled, settings.autoLockEnabled, !lockedOut, !holdAutoUnlock,
              now < autoUnlockArmedUntil, LockMonitor.isLocked else { return false }
        for d in devices {
            guard let r = readings[d.id], now.timeIntervalSince(r.at) <= 12, r.rssi >= cfg.near,
                  trackers[d.id]?.state == .near,
                  Verify.faceIDIsRecent(r.faceIDAt, window: TimeInterval(settings.faceIDWindow.rawValue), now: now) else { continue }
            autoUnlockArmedUntil = .distantPast   // one attempt per wake
            silentUnlockAt = Date()
            Task {
                do { try await ScreenController.unlock(); audit.record("Auto-unlocked: \(d.name) is near") }
                catch { unlockFailed("Auto-unlock failed", error) }
            }
            return true
        }
        return false
    }

    var proximitySummary: String {
        guard let d = devices.first else { return "No device paired" }
        let rssi = freshRSSI(d.id).map { " (\(Int($0)) dBm)" } ?? ""
        switch trackers[d.id]?.state ?? .unknown {
        case .unknown: return "\(d.name): not seen yet"
        case .near: return "\(d.name): near\(rssi)"
        case .away: return "\(d.name): away\(rssi)"
        }
    }

    // MARK: Calibration

    struct Calibration {
        enum Stage { case intro, measuringDesk, midway, measuringAway, done, failed }
        var stage = Stage.intro
        var deskAvg: Double?
        var message: String?
    }

    func startCalibration() { calibration = Calibration() }
    func endCalibration() { calibration = nil; collecting = false }

    /// Collects readings for a few seconds. The phone app must be open and unlocked so it can sign reports.
    func measureCalibrationStep() async {
        guard var c = calibration else { return }
        let atDesk = c.stage == .intro
        guard atDesk || c.stage == .midway else { return }
        c.stage = atDesk ? .measuringDesk : .measuringAway
        calibration = c
        calSamples = []; collecting = true
        try? await Task.sleep(for: .seconds(8))
        collecting = false
        guard var c = calibration else { return }
        guard calSamples.count >= 2 else {
            c.stage = .failed; c.message = "No readings. Keep the MacUnlock app open and unlocked on your phone."
            calibration = c; return
        }
        let avg = calSamples.reduce(0, +) / Double(calSamples.count)
        if atDesk { c.deskAvg = avg; c.stage = .midway; calibration = c; return }
        let desk = c.deskAvg ?? avg, spread = desk - avg
        guard spread >= 15 else {
            c.stage = .failed; c.message = "Only \(Int(spread)) dB difference. Walk further away (or put a wall between) and try again."
            calibration = c; return
        }
        let away = (avg + 0.25 * spread).rounded()
        settings.awayThreshold = away
        settings.nearThreshold = (away + max(6, 0.35 * spread)).rounded()
        c.stage = .done
        c.message = "Away below \(Int(settings.awayThreshold)) dBm, near above \(Int(settings.nearThreshold)) dBm."
        calibration = c
        audit.record("Calibrated: \(c.message ?? "")")
    }

    private func issueChallengesIfLocked() {
        guard LockMonitor.isLocked else { return }
        for d in devices { issueChallenge(for: d.id) }
    }

    private func issueChallenge(for deviceID: UUID) {
        guard let identity, !lockedOut, ble.subscriberCount > 0 else { return }
        // A phone that is connected but far away shouldn't be pestered; a reconnecting one (not yet authenticated) should.
        if trackers[deviceID]?.state == .away && authedCentrals.values.contains(deviceID) { return }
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
            case .presenceReport: try handlePresence(env)
            case .challenge, .pairingResponse, .macState: throw UnlockError.wrongMessageType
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
        markAuthed(dev)
        guard a.approved else { audit.record("Unlock denied on \(dev.name)"); return }
        Task {
            do { try await ScreenController.unlock(); audit.record("Unlocked by \(dev.name)") }
            catch { unlockFailed("Unlock failed", error) }
        }
    }

    private func handleLock(_ env: Envelope) throws {
        guard let identity else { return }
        let dev = try device(for: env)
        _ = try Verify.lockCommand(env, macID: identity.id, deviceID: dev.id,
                                   phonePresenceKey: try key(dev.presenceKey), guard: &replay)
        markAuthed(dev)
        holdAutoUnlock = true
        audit.record("Locked by \(dev.name)")
        ScreenController.lock()
    }

    private func handleUnlockRequest(_ env: Envelope) throws {
        guard let identity else { return }
        let dev = try device(for: env)
        _ = try Verify.unlockRequest(env, macID: identity.id, deviceID: dev.id,
                                     phonePresenceKey: try key(dev.presenceKey), guard: &replay)
        markAuthed(dev)
        audit.record("Unlock requested from \(dev.name)")
        ScreenController.wakeDisplay()
        issueChallengesIfLocked()
    }

    private func handlePresence(_ env: Envelope) throws {
        guard let identity else { return }
        let dev = try device(for: env)
        let r = try Verify.presence(env, macID: identity.id, deviceID: dev.id,
                                    phonePresenceKey: try key(dev.presenceKey), guard: &replay)
        markAuthed(dev)
        readings[dev.id] = Reading(rssi: Double(r.rssi), faceIDAt: r.faceIDAt, at: Date())
        // A relaunched phone app forgets the state while the link stays up; refresh it now and then.
        if Date().timeIntervalSince(stateSentAt[dev.id] ?? .distantPast) > 20 { sendState(to: dev.id) }
        if collecting { calSamples.append(Double(r.rssi)) }
        evaluate()
        tryAutoUnlock()
    }

    /// A Bluetooth connection counts as "the phone" only after it has sent a valid signed message.
    private func markAuthed(_ dev: PairedDevice) {
        guard let c = currentCentral, authedCentrals[c] == nil else { return }
        authedCentrals[c] = dev.id
        if knownCentrals[c] != dev.id { knownCentrals[c] = dev.id }
        sendState(to: dev.id)   // first signed message on this connection: tell the phone the current state
    }

    /// After 5 failures in 5 minutes, stop issuing challenges until the next manual login.
    /// A local problem (no Accessibility, no stored password, not locked) is not a sign of attack: record it, don't count it.
    private func unlockFailed(_ what: String, _ error: Error) {
        if error is ScreenController.UnlockFailure { audit.record("\(what) failed: \(error)"); refreshStatus() }
        else { fail("\(what) failed: \(error)") }
    }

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
        ble.advertise()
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

    /// A phone subscribed. If this Bluetooth identity proved itself before, count it as that phone straight away.
    private func subscribed(_ central: UUID) {
        if authedCentrals[central] == nil, let d = knownCentrals[central], devices.contains(where: { $0.id == d }) {
            authedCentrals[central] = d
            sendState(to: d)
            evaluate()
        }
        issueChallengesIfLocked()
    }

    func rename(_ device: PairedDevice, to name: String) {
        guard let i = devices.firstIndex(where: { $0.id == device.id }) else { return }
        devices[i].name = name
        try? store.save(devices)
    }

    func remove(_ device: PairedDevice) {
        devices.removeAll { $0.id == device.id }
        knownCentrals = knownCentrals.filter { $0.value != device.id }
        trackers[device.id] = nil; readings[device.id] = nil
        try? store.save(devices)
        audit.record("Removed \(device.name)")
    }
}

// MARK: Garmin watch (D30, docs/GARMIN.md)

extension Agent {
    var watchWindowSummary: String {
        guard let last = lastPasswordUnlock,
              WatchPolicy.windowOpen(lastPasswordUnlock: last, window: TimeInterval(settings.watchWindow.rawValue))
        else { return "Watch needs the Mac password typed once first" }
        let until = last.addingTimeInterval(TimeInterval(settings.watchWindow.rawValue))
        return "Watch accepted until \(until.formatted(date: .omitted, time: .shortened))"
    }

    func startWatchPairing() { watchPairing = WatchPairingSession(); updateWatchAdvertising() }

    func cancelWatchPairing() {
        if watchPairing?.watchID != nil { ble.sendWatch(Watch.result(.rejected)) }
        watchPairing = nil; updateWatchAdvertising()
    }

    func watchCodeMatches() { watchPairing?.stage = .password }

    func submitWatchPassword(_ password: String, name: String) {
        guard let p = watchPairing, let id = p.watchID, let secret = p.secret else { return }
        guard PasswordStore.verify(password) else { watchPairing?.error = "That password is wrong."; return }
        do {
            try PasswordStore.save(password)
            try watchStore.setSecret(secret, for: id)
            watches.removeAll { $0.id == id }
            watches.append(PairedWatch(id: id, name: name))
            try watchStore.save(watches)
            ble.sendWatch(Watch.pairDone(secret: secret))
            lastPasswordUnlock = Date()   // the password was just typed
            audit.record("Paired with \(name)")
            watchPairing = nil; updateWatchAdvertising()
        } catch { watchPairing?.error = "Could not save: \(error)" }
    }

    func renameWatch(_ w: PairedWatch, to name: String) {
        guard let i = watches.firstIndex(where: { $0.id == w.id }) else { return }
        watches[i].name = name
        try? watchStore.save(watches)
    }

    func removeWatch(_ w: PairedWatch) {
        watches.removeAll { $0.id == w.id }
        watchStore.deleteSecret(w.id)
        watchPending[w.id] = nil; watchFailures[w.id] = nil
        try? watchStore.save(watches)
        updateWatchAdvertising()
        audit.record("Removed \(w.name)")
    }

    /// The Mac stops advertising once a phone connects; a watch could then never find it.
    private func updateWatchAdvertising() { ble.keepAdvertising = !watches.isEmpty || watchPairing != nil }

    fileprivate func receiveWatch(_ frame: Data) {
        do {
            switch Watch.kind(of: frame) {
            case .pairHello: try watchPairHello(frame)
            case .hello: try watchHello(frame)
            case .proof: try watchProof(frame)
            default: throw UnlockError.wrongMessageType
            }
        } catch { audit.record("Rejected watch message: \(error)") }
    }

    private func watchPairHello(_ frame: Data) throws {
        guard var p = watchPairing, p.stage == .waitingForWatch, let identity else { throw UnlockError.unexpectedParty }
        let hello = try Watch.PairKey(frame, kind: .pairHello)
        let r = try p.mac.accept(hello, macID: identity.id)
        p.watchID = hello.id; p.secret = r.secret; p.code = r.code; p.stage = .confirmCode
        watchPairing = p
        ble.sendWatch(p.mac.reply(macID: identity.id))
    }

    /// Any watch can ask; only a paired, not locked-out one gets a challenge.
    private func watchHello(_ frame: Data) throws {
        guard let identity else { return }
        let h = try Watch.Hello(frame)
        guard watches.contains(where: { $0.id == h.watchID }) else { ble.sendWatch(Watch.result(.unknownWatch)); return }
        guard (watchFailures[h.watchID] ?? 0) < 5 else { ble.sendWatch(Watch.result(.lockedOut)); return }
        let c = Watch.Challenge.make(macID: identity.id, watchID: h.watchID, action: h.action).encoded
        watchPending[h.watchID] = c
        ble.sendWatch(c)
    }

    private func watchProof(_ frame: Data) throws {
        let claimed = try Watch.Proof(frame)
        guard let w = watches.first(where: { $0.id == claimed.watchID }),
              let issued = watchPending.removeValue(forKey: w.id),   // single use, whatever happens next
              let secret = try watchStore.secret(w.id) else { throw UnlockError.unexpectedParty }
        let proof: Watch.Proof
        do { proof = try Verify.watchProof(frame, issued: issued, secret: secret) } catch {
            let n = (watchFailures[w.id] ?? 0) + 1
            watchFailures[w.id] = n
            if n == 5 { audit.record("\(w.name) locked out after 5 bad proofs: type the Mac password to re-enable it") }
            ble.sendWatch(Watch.result(.rejected))
            throw error
        }
        watchFailures[w.id] = nil
        if try Watch.Challenge(issued).action == .lock {
            holdAutoUnlock = true
            audit.record("Locked by \(w.name)")
            ScreenController.lock()
            ble.sendWatch(Watch.result(.locked))
            return
        }
        let window = TimeInterval(settings.watchWindow.rawValue)
        let refused: Watch.Result? =
            !LockMonitor.isLocked ? .notLocked :
            Double(proof.rssi) < settings.watchNearThreshold ? .tooFar :
            !WatchPolicy.windowOpen(lastPasswordUnlock: lastPasswordUnlock, window: window) ? .passwordNeeded :
            !WatchPolicy.wornSincePassword(lastPasswordUnlock: lastPasswordUnlock, wornSince: proof.wornSince) ? .takenOff : nil
        if let refused {
            audit.record("\(w.name) unlock refused: \(refused) (\(proof.rssi) dBm)")
            ble.sendWatch(Watch.result(refused))
            return
        }
        silentUnlockAt = Date()
        Task {
            do {
                try await ScreenController.unlock()
                audit.record("Unlocked by \(w.name) (\(proof.rssi) dBm)")
                ble.sendWatch(Watch.result(.unlocked))
            } catch {
                silentUnlockAt = nil
                ble.sendWatch(Watch.result(.failed))
                unlockFailed("Watch unlock", error)
            }
        }
    }
}

private extension Envelope {
    /// UNVERIFIED expiry hint, used only to drop our own old challenges from `pending`.
    private struct H: Decodable { var expiresAt: Date }
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
    var expiryHint: Date? { (try? Self.decoder.decode(H.self, from: payload))?.expiresAt }
}
