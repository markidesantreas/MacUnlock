import Testing
import Foundation
import CryptoKit
@testable import UnlockKit

private struct Fixture {
    let macKey = P256.Signing.PrivateKey(), approvalKey = P256.Signing.PrivateKey(), presenceKey = P256.Signing.PrivateKey()
    let macID = UUID(), deviceID = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
    var challenge: Challenge { Challenge.make(macID: macID, deviceID: deviceID, action: .unlock, now: now) }
    func issued() throws -> Envelope { try Envelope.seal(challenge, signer: macKey) }
    func approve(_ issued: Envelope, signer: P256.Signing.PrivateKey? = nil) throws -> Envelope {
        let a = Approval(macID: macID, deviceID: deviceID, challengeDigest: Challenge.digest(of: issued), approved: true)
        return try Envelope.seal(a, signer: signer ?? approvalKey)
    }
}

@Test func envelopeRoundTrip() throws {
    let f = Fixture(); let env = try f.issued()
    let back = try Envelope.decode(env.encoded())
    #expect(try back.open(Challenge.self, signedBy: f.macKey.publicKey).macID == f.macID)
}

@Test func tamperedPayloadRejected() throws {
    let f = Fixture(); var env = try f.issued()
    env.payload[env.payload.startIndex + 2] ^= 1
    #expect(throws: UnlockError.self) { try env.open(Challenge.self, signedBy: f.macKey.publicKey) }
}

@Test func wrongKeyAndWrongTypeRejected() throws {
    let f = Fixture(); let env = try f.issued()
    #expect(throws: UnlockError.badSignature) { try env.open(Challenge.self, signedBy: f.approvalKey.publicKey) }
    #expect(throws: UnlockError.wrongMessageType) { try env.open(Approval.self, signedBy: f.macKey.publicKey) }
}

@Test func unsupportedVersionRejected() throws {
    let f = Fixture(); var env = try f.issued(); env.version = 99
    #expect(throws: UnlockError.unsupportedVersion(99)) { try env.open(Challenge.self, signedBy: f.macKey.publicKey) }
}

@Test func approvalAcceptedOnceThenReplayRejected() throws {
    let f = Fixture(); let issued = try f.issued(); let ap = try f.approve(issued)
    var guardStore = ReplayGuard()
    let now = f.now.addingTimeInterval(2)
    _ = try Verify.approval(ap, issued: issued, macKey: f.macKey.publicKey, phoneApprovalKey: f.approvalKey.publicKey, guard: &guardStore, now: now)
    #expect(throws: UnlockError.replayed) {
        try Verify.approval(ap, issued: issued, macKey: f.macKey.publicKey, phoneApprovalKey: f.approvalKey.publicKey, guard: &guardStore, now: now)
    }
}

@Test func expiredApprovalRejected() throws {
    let f = Fixture(); let issued = try f.issued(); let ap = try f.approve(issued)
    var g = ReplayGuard()
    #expect(throws: UnlockError.expired) {
        try Verify.approval(ap, issued: issued, macKey: f.macKey.publicKey, phoneApprovalKey: f.approvalKey.publicKey, guard: &g, now: f.now.addingTimeInterval(31))
    }
}

@Test func approvalForOtherChallengeRejected() throws {
    let f = Fixture(); let issued = try f.issued(); let other = try f.issued()
    var g = ReplayGuard()
    #expect(throws: UnlockError.digestMismatch) {
        try Verify.approval(try f.approve(other), issued: issued, macKey: f.macKey.publicKey, phoneApprovalKey: f.approvalKey.publicKey, guard: &g, now: f.now)
    }
}

@Test func approvalSignedByWrongKeyRejected() throws {
    let f = Fixture(); let issued = try f.issued(); var g = ReplayGuard()
    let ap = try f.approve(issued, signer: f.presenceKey)
    #expect(throws: UnlockError.badSignature) {
        try Verify.approval(ap, issued: issued, macKey: f.macKey.publicKey, phoneApprovalKey: f.approvalKey.publicKey, guard: &g, now: f.now)
    }
}

@Test func phoneRejectsChallengeFromUnknownMacOrForOtherDevice() throws {
    let f = Fixture(); let env = try f.issued()
    #expect(throws: UnlockError.badSignature) {
        try Verify.challenge(env, macKey: P256.Signing.PrivateKey().publicKey, macID: f.macID, deviceID: f.deviceID, now: f.now)
    }
    #expect(throws: UnlockError.unexpectedParty) {
        try Verify.challenge(env, macKey: f.macKey.publicKey, macID: f.macID, deviceID: UUID(), now: f.now)
    }
    #expect(throws: UnlockError.expired) {
        try Verify.challenge(env, macKey: f.macKey.publicKey, macID: f.macID, deviceID: f.deviceID, now: f.now.addingTimeInterval(60))
    }
}

@Test func dismissVerifiesOnPhoneButIsNeverApprovable() throws {
    let f = Fixture()
    let env = try Envelope.seal(Challenge.make(macID: f.macID, deviceID: f.deviceID, action: .dismiss, now: f.now), signer: f.macKey)
    #expect(try Verify.challenge(env, macKey: f.macKey.publicKey, macID: f.macID, deviceID: f.deviceID, now: f.now).action == .dismiss)
    var replay = ReplayGuard()
    #expect(throws: UnlockError.wrongMessageType) {
        try Verify.approval(try f.approve(env), issued: env, macKey: f.macKey.publicKey,
                            phoneApprovalKey: f.approvalKey.publicKey, guard: &replay, now: f.now)
    }
}

@Test func lockCommandOnceOnly() throws {
    let f = Fixture(); let cmd = LockCommand.make(macID: f.macID, deviceID: f.deviceID, now: f.now)
    let env = try Envelope.seal(cmd, signer: f.presenceKey); var g = ReplayGuard()
    _ = try Verify.lockCommand(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.presenceKey.publicKey, guard: &g, now: f.now)
    #expect(throws: UnlockError.replayed) {
        try Verify.lockCommand(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.presenceKey.publicKey, guard: &g, now: f.now)
    }
}

@Test func replayGuardRejectsFutureDatedAndPrunes() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000); var g = ReplayGuard()
    #expect(throws: UnlockError.notYetValid) {
        try g.accept(nonce: Data([1]), issuedAt: now.addingTimeInterval(60), expiresAt: now.addingTimeInterval(90), now: now)
    }
    try g.accept(nonce: Data([2]), issuedAt: now, expiresAt: now.addingTimeInterval(30), now: now)
    // after expiry the old nonce is pruned (a stale replay is caught by expiry instead)
    #expect(throws: UnlockError.expired) {
        try g.accept(nonce: Data([2]), issuedAt: now, expiresAt: now.addingTimeInterval(30), now: now.addingTimeInterval(31))
    }
}

@Test func pairingRoundTripAndCodesMatch() throws {
    let f = Fixture(); let token = randomNonce()
    let env = try Pairing.makeRequest(macID: f.macID, deviceID: f.deviceID, token: token, approval: f.approvalKey, presence: f.presenceKey)
    let r = try Pairing.verifyRequest(env, macID: f.macID, token: token)
    let phone = Pairing.confirmationCode(macKey: f.macKey.publicKey, approvalKey: f.approvalKey.publicKey, presenceKey: f.presenceKey.publicKey, token: token)
    let mac = Pairing.confirmationCode(macKey: f.macKey.publicKey,
                                       approvalKey: try .init(rawRepresentation: r.approvalKey),
                                       presenceKey: try .init(rawRepresentation: r.presenceKey), token: token)
    #expect(phone == mac); #expect(phone.count == 6)
    #expect(phone != Pairing.confirmationCode(macKey: f.macKey.publicKey, approvalKey: f.approvalKey.publicKey,
                                              presenceKey: P256.Signing.PrivateKey().publicKey, token: token))
}

@Test func pairingRejectsWrongTokenAndBadPresenceProof() throws {
    let f = Fixture(); let token = randomNonce()
    let env = try Pairing.makeRequest(macID: f.macID, deviceID: f.deviceID, token: token, approval: f.approvalKey, presence: f.presenceKey)
    #expect(throws: UnlockError.unexpectedParty) { try Pairing.verifyRequest(env, macID: f.macID, token: randomNonce()) }
    // attacker re-signs a request that claims someone else's presence key
    var r = try Pairing.verifyRequest(env, macID: f.macID, token: token)
    r.presenceKey = P256.Signing.PrivateKey().publicKey.rawRepresentation
    let forged = try Envelope.seal(r, signer: f.approvalKey)
    #expect(throws: UnlockError.badSignature) { try Pairing.verifyRequest(forged, macID: f.macID, token: token) }
}

@Test func chunkingRoundTripOutOfOrderAndErrors() throws {
    let data = Data((0..<500).map { UInt8($0 % 251) })
    var frames = try Chunker.split(data, messageID: 0x1234, mtu: 100)
    #expect(frames.count == 6); #expect(frames.allSatisfy { $0.count <= 100 })
    frames.reverse()
    var r = Reassembler(); var out: Data?
    for f in frames { out = try r.add(f) }
    #expect(out == data)
    #expect(throws: UnlockError.chunkError) { try Chunker.split(Data(count: 100_000), messageID: 1, mtu: 20) }
    #expect(throws: UnlockError.chunkError) { var r2 = Reassembler(); _ = try r2.add(Data([0, 1])) }
}

@Test func secureEnclaveKeySignsWhenAvailable() throws {
    guard SecureEnclave.isAvailable else { return }   // skipped on CI/VMs; real check happens on device
    let key = try SecureEnclave.P256.Signing.PrivateKey()
    let env = try Envelope.seal(Challenge.make(macID: UUID(), deviceID: UUID(), action: .unlock), signer: key)
    _ = try env.open(Challenge.self, signedBy: key.publicKey)
}

@Test func unlockRequestOnceOnlyAndQRRoundTrip() throws {
    let f = Fixture(); var g = ReplayGuard()
    let env = try Envelope.seal(UnlockRequest.make(macID: f.macID, deviceID: f.deviceID, now: f.now), signer: f.presenceKey)
    _ = try Verify.unlockRequest(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.presenceKey.publicKey, guard: &g, now: f.now)
    #expect(throws: UnlockError.replayed) {
        try Verify.unlockRequest(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.presenceKey.publicKey, guard: &g, now: f.now)
    }
    let qr = PairingQR(macID: f.macID, macName: "Mac", macKey: f.macKey.publicKey.rawRepresentation, token: randomNonce())
    #expect(try PairingQR.decode(qr.encoded()) == qr)
    #expect(throws: UnlockError.malformed) { try PairingQR.decode("nope") }
}

// MARK: Presence and proximity

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let cfg = ProximityConfig(near: -65, away: -80, lockDelay: 60)

@Test func presenceReportVerifiedOnceAndFaceIDWindow() throws {
    let f = Fixture(); var g = ReplayGuard()
    let r = PresenceReport.make(macID: f.macID, deviceID: f.deviceID, rssi: -60, faceIDAt: f.now.addingTimeInterval(-600), now: f.now)
    let env = try Envelope.seal(r, signer: f.presenceKey)
    let got = try Verify.presence(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.presenceKey.publicKey, guard: &g, now: f.now)
    #expect(got.rssi == -60)
    #expect(throws: UnlockError.replayed) {
        try Verify.presence(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.presenceKey.publicKey, guard: &g, now: f.now)
    }
    #expect(throws: UnlockError.badSignature) {   // approval key must not be accepted for presence
        var g2 = ReplayGuard()
        return try Verify.presence(env, macID: f.macID, deviceID: f.deviceID, phonePresenceKey: f.approvalKey.publicKey, guard: &g2, now: f.now)
    }
    #expect(Verify.faceIDIsRecent(r.faceIDAt, window: 3600, now: f.now))
    #expect(!Verify.faceIDIsRecent(r.faceIDAt, window: 300, now: f.now))
    #expect(!Verify.faceIDIsRecent(nil, window: 3600, now: f.now))
    #expect(!Verify.faceIDIsRecent(f.now.addingTimeInterval(3600), window: 7200, now: f.now))   // dated in the future
}

@Test func smootherAveragesAndResets() {
    var s = RSSISmoother(alpha: 0.5)
    #expect(s.add(-60) == -60); #expect(s.add(-80) == -70)
    s.reset(); #expect(s.value == nil)
}

@Test func locksOnlyAfterDelayWhenDisconnected() {
    var t = ProximityTracker()
    t.update(connected: true, rssi: -50, config: cfg, now: t0)
    t.update(connected: false, rssi: nil, config: cfg, now: t0.addingTimeInterval(10))
    #expect(!t.shouldLock(config: cfg, now: t0.addingTimeInterval(69)))
    #expect(t.shouldLock(config: cfg, now: t0.addingTimeInterval(70)))
}

@Test func neverSeenPhoneNeverLocks() {
    var t = ProximityTracker()
    t.update(connected: false, rssi: nil, config: cfg, now: t0)
    #expect(!t.shouldLock(config: cfg, now: t0.addingTimeInterval(9999)))
}

@Test func hysteresisBandKeepsState() {
    var t = ProximityTracker()
    t.update(connected: true, rssi: -50, config: cfg, now: t0)
    t.update(connected: true, rssi: -72, config: cfg, now: t0)      // between away and near: stays near
    #expect(t.state == .near)
    t.update(connected: true, rssi: -85, config: cfg, now: t0)
    #expect(t.state == .away)
    t.update(connected: true, rssi: -72, config: cfg, now: t0)      // between: stays away
    #expect(t.state == .away)
    let approached = t.update(connected: true, rssi: -60, config: cfg, now: t0)
    #expect(approached)   // approach reported once
    #expect(t.state == .near)
}

@Test func lockedPhoneWithoutReadingsStaysNear() {
    var t = ProximityTracker()
    t.update(connected: true, rssi: -55, config: cfg, now: t0)
    for i in 1...200 { t.update(connected: true, rssi: nil, config: cfg, now: t0.addingTimeInterval(Double(i))) }
    #expect(t.state == .near)
    #expect(!t.shouldLock(config: cfg, now: t0.addingTimeInterval(1000)))
}

@Test func reconnectingWithoutReadingCountsAsApproach() {
    var t = ProximityTracker()
    t.update(connected: true, rssi: -55, config: cfg, now: t0)
    t.update(connected: false, rssi: nil, config: cfg, now: t0.addingTimeInterval(5))
    let approached = t.update(connected: true, rssi: nil, config: cfg, now: t0.addingTimeInterval(20))
    #expect(approached)
    #expect(t.state == .near)
}

@Test func noRelockAfterLockUntilPhoneReturns() {
    var t = ProximityTracker()
    t.update(connected: true, rssi: -50, config: cfg, now: t0)
    t.update(connected: false, rssi: nil, config: cfg, now: t0)
    #expect(t.shouldLock(config: cfg, now: t0.addingTimeInterval(61)))
    t.didLock()
    #expect(!t.shouldLock(config: cfg, now: t0.addingTimeInterval(500)))   // user unlocks manually while phone is away
    t.update(connected: true, rssi: -50, config: cfg, now: t0.addingTimeInterval(600))
    t.update(connected: false, rssi: nil, config: cfg, now: t0.addingTimeInterval(700))
    #expect(t.shouldLock(config: cfg, now: t0.addingTimeInterval(761)))
}

@Test func macStateVerifiedOnlyFromPairedMacForThisPhone() throws {
    let f = Fixture()
    let env = try Envelope.seal(MacState.make(macID: f.macID, deviceID: f.deviceID, locked: true, now: f.now), signer: f.macKey)
    #expect(try Verify.macState(env, macKey: f.macKey.publicKey, macID: f.macID, deviceID: f.deviceID, now: f.now).locked)
    #expect(throws: UnlockError.badSignature) { try Verify.macState(env, macKey: f.approvalKey.publicKey, macID: f.macID, deviceID: f.deviceID, now: f.now) }
    #expect(throws: UnlockError.unexpectedParty) { try Verify.macState(env, macKey: f.macKey.publicKey, macID: f.macID, deviceID: UUID(), now: f.now) }
    #expect(throws: UnlockError.expired) { try Verify.macState(env, macKey: f.macKey.publicKey, macID: f.macID, deviceID: f.deviceID, now: f.now.addingTimeInterval(31)) }
}

@Test func pairingRequestCarriesDeviceNameAndOldRequestsStillDecode() throws {
    let a = P256.Signing.PrivateKey(), p = P256.Signing.PrivateKey(), macID = UUID(), token = Data(repeating: 7, count: 16)
    let env = try Pairing.makeRequest(macID: macID, deviceID: UUID(), token: token, approval: a, presence: p, deviceName: "iPad")
    #expect(try Pairing.verifyRequest(env, macID: macID, token: token).deviceName == "iPad")
    let old = try Pairing.makeRequest(macID: macID, deviceID: UUID(), token: token, approval: a, presence: p)
    #expect(try Pairing.verifyRequest(old, macID: macID, token: token).deviceName == nil)
}
