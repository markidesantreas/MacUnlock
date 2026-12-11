import Testing
import Foundation
import CryptoKit
@testable import UnlockKit

private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
private func unhex(_ s: String) -> Data {
    Data(stride(from: 0, to: s.count, by: 2).map { i in
        UInt8(s[s.index(s.startIndex, offsetBy: i)..<s.index(s.startIndex, offsetBy: i + 2)], radix: 16)!
    })
}

/// Known-answer values. The watch's unit tests (garmin/macUnlock/source/WatchCryptoTests.mc) check the same numbers.
/// Keys are given as Garmin private-key bytes (little-endian): watch = 01...20, Mac = 21...40.
private enum KAT {
    static let watchPriv = Data(1...32), macPriv = Data(33...64)
    static let macID = Watch.uuid(Data(0xA0...0xAF)), watchID = Watch.uuid(Data(0xB0...0xBF))
    /// Recorded from the Connect IQ simulator (fēnix 8 47mm, SDK 9.3): KeyPair(privateKey: 01...20).getPublicKey().getBytes()
    static let garminWatchPub = "8fc2372e36778fc75918ec3923166b0b4ff819a89fd9f7594d8a2d16d584e121f18b1e2d7ec48bf8e3c9b154a465ed7dbc561a66cd43102e462a3ffedb9a28f9"
    /// Recorded from the simulator: KeyAgreement(01...20) with the public key of 21...40, generateSecret()
    static let garminShared = "17bc78507980935a506e2c0ff6eabbe94cbb782d0aabbbc47729c9e8c1ac8550"
    static let secret = "dfc84e0cfbbab8c8291c3aec6d8f014fa81dab9ce87dd16cc6496cdd435fbc45"
    static let code = "392736"   // hash prefix c6263520 > Int32.max: catches signed overflow on the watch
    static let pairedTag = "da6f9e61c4ab80f6990688f7763989be0d64a63fc9d7bc12365239517397e6c0"
    static let challenge = Watch.Challenge(macID: macID, watchID: watchID, action: .unlock, nonce: Data(0xC0...0xCF), expiresAt: 1_800_000_015)
    static let proofMac = "60d9903c44d788806aa4c8cab0891fd6013f22187f7ad2142e2eaf15e416a447"   // rssi -58, wornSince 1_799_990_000
    static func macKey() throws -> P256.KeyAgreement.PrivateKey { try .init(rawRepresentation: Data(macPriv.reversed())) }
    static func watchKey() throws -> P256.KeyAgreement.PrivateKey { try .init(rawRepresentation: Data(watchPriv.reversed())) }
}

@Test func garminKeyFormatMatchesSimulator() throws {
    // Garmin private keys, public keys and shared secrets are little-endian; swapHalves converts.
    #expect(hex(Watch.swapHalves(try KAT.watchKey().publicKey.rawRepresentation)) == KAT.garminWatchPub)
    let shared = try KAT.watchKey().sharedSecretFromKeyAgreement(with: try KAT.macKey().publicKey).withUnsafeBytes { Data($0) }
    #expect(hex(Data(shared.reversed())) == KAT.garminShared)
}

@Test func pairingKnownAnswer() throws {
    let mac = Watch.MacPairing(privateKey: try KAT.macKey())
    let hello = Watch.PairKey(kind: .pairHello, id: KAT.watchID, garminKey: unhex(KAT.garminWatchPub))
    let r = try mac.accept(try Watch.PairKey(hello.encoded, kind: .pairHello), macID: KAT.macID)
    #expect(hex(r.secret) == KAT.secret)
    #expect(r.code == KAT.code)
    #expect(hex(Watch.pairedTag(secret: r.secret)) == KAT.pairedTag)
    let p = Watch.Proof.make(challenge: KAT.challenge.encoded, rssi: -58, wornSince: 1_799_990_000, watchID: KAT.watchID, secret: r.secret)
    #expect(hex(p.mac) == KAT.proofMac)
}

@Test func bothSidesAgreeOnSecretAndCode() throws {
    let mac = Watch.MacPairing(), watch = P256.KeyAgreement.PrivateKey()
    let macID = UUID(), watchID = UUID()
    // Watch side, done the way the watch app does it: Garmin-format keys, little-endian shared secret reversed.
    let reply = try Watch.PairKey(mac.reply(macID: macID), kind: .pairReply)
    let macPub = try P256.KeyAgreement.PublicKey(rawRepresentation: Watch.swapHalves(reply.garminKey))
    let shared = try watch.sharedSecretFromKeyAgreement(with: macPub).withUnsafeBytes { Data($0) }
    let watchSecret = Watch.secret(sharedBE: shared, macID: reply.id, watchID: watchID)
    let watchCode = Watch.code(macKeyBE: macPub.rawRepresentation, watchKeyBE: watch.publicKey.rawRepresentation)

    let hello = Watch.PairKey(kind: .pairHello, id: watchID, garminKey: Watch.swapHalves(watch.publicKey.rawRepresentation))
    let r = try mac.accept(try Watch.PairKey(hello.encoded, kind: .pairHello), macID: macID)
    #expect(r.secret == watchSecret)
    #expect(r.code == watchCode)
    #expect(Watch.pairDone(secret: r.secret).suffix(32) == Watch.pairedTag(secret: watchSecret))
}

@Test func pairingRejectsKeyNotOnCurve() {
    let bad = Watch.PairKey(kind: .pairHello, id: UUID(), garminKey: Data(repeating: 7, count: 64))
    #expect(throws: UnlockError.self) { try Watch.MacPairing().accept(bad, macID: UUID()) }
}

private struct WatchFixture {
    let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    let macID = UUID(), watchID = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
    var issued: Data { Watch.Challenge.make(macID: macID, watchID: watchID, action: .unlock, now: now).encoded }
}

@Test func watchProofAcceptedAndReportsRSSI() throws {
    let f = WatchFixture(), issued = f.issued
    let proof = Watch.Proof.make(challenge: issued, rssi: -58, wornSince: 1_799_990_000, watchID: f.watchID, secret: f.secret).encoded
    let p = try Verify.watchProof(proof, issued: issued, secret: f.secret, now: f.now)
    #expect(p.rssi == -58)
}

@Test func watchProofRejectsWrongSecretTamperingExpiryAndOtherWatch() throws {
    let f = WatchFixture(), issued = f.issued
    let good = Watch.Proof.make(challenge: issued, rssi: -60, wornSince: 1_799_990_000, watchID: f.watchID, secret: f.secret)
    let wrongKey = Watch.Proof.make(challenge: issued, rssi: -60, wornSince: 1_799_990_000, watchID: f.watchID, secret: Data(repeating: 1, count: 32)).encoded
    #expect(throws: UnlockError.badSignature) { try Verify.watchProof(wrongKey, issued: issued, secret: f.secret, now: f.now) }
    var louder = good; louder.rssi = -40   // a relay can't raise the reported signal
    #expect(throws: UnlockError.badSignature) { try Verify.watchProof(louder.encoded, issued: issued, secret: f.secret, now: f.now) }
    var earlier = good; earlier.wornSince = 1   // nor move the time the watch went on the wrist
    #expect(throws: UnlockError.badSignature) { try Verify.watchProof(earlier.encoded, issued: issued, secret: f.secret, now: f.now) }
    #expect(throws: UnlockError.expired) {
        try Verify.watchProof(good.encoded, issued: issued, secret: f.secret, now: f.now.addingTimeInterval(Watch.challengeLifetime + 1))
    }
    var other = good; other.watchID = UUID()
    #expect(throws: UnlockError.unexpectedParty) { try Verify.watchProof(other.encoded, issued: issued, secret: f.secret, now: f.now) }
    // A proof for one challenge doesn't answer another.
    let second = Watch.Challenge.make(macID: f.macID, watchID: f.watchID, action: .unlock, now: f.now).encoded
    #expect(throws: UnlockError.badSignature) { try Verify.watchProof(good.encoded, issued: second, secret: f.secret, now: f.now) }
}

@Test func watchFramesRoundTripAndRejectBadLengths() throws {
    let f = WatchFixture()
    let c = Watch.Challenge.make(macID: f.macID, watchID: f.watchID, action: .lock, now: f.now)
    #expect(try Watch.Challenge(c.encoded) == c)
    #expect(c.encoded.count == 55)
    let h = Watch.Hello(watchID: f.watchID, action: .unlock)
    #expect(try Watch.Hello(h.encoded) == h)
    #expect(Watch.kind(of: h.encoded) == .hello)
    #expect(try Watch.decodeResult(Watch.result(.passwordNeeded)) == .passwordNeeded)
    #expect(throws: UnlockError.malformed) { try Watch.Hello(h.encoded.dropLast()) }
    #expect(throws: UnlockError.malformed) { try Watch.Challenge(h.encoded) }
    #expect(Watch.kind(of: Data([9, 1])) == nil)
}

@Test func watchWindowRule() {
    let now = Date(timeIntervalSince1970: 1_800_000_000), eight: TimeInterval = 8 * 3600
    #expect(WatchPolicy.windowOpen(lastPasswordUnlock: now.addingTimeInterval(-60), window: eight, now: now))
    #expect(!WatchPolicy.windowOpen(lastPasswordUnlock: now.addingTimeInterval(-eight), window: eight, now: now))
    #expect(!WatchPolicy.windowOpen(lastPasswordUnlock: nil, window: eight, now: now))   // after a restart
    #expect(!WatchPolicy.windowOpen(lastPasswordUnlock: now.addingTimeInterval(3600), window: eight, now: now))  // clock in the future
}

@Test func watchMustStayOnWristSincePassword() {
    let typed = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(WatchPolicy.wornSincePassword(lastPasswordUnlock: typed, wornSince: 1_799_000_000))       // worn before, kept on
    #expect(WatchPolicy.wornSincePassword(lastPasswordUnlock: typed, wornSince: 1_800_000_030))       // clocks 30 s apart
    #expect(!WatchPolicy.wornSincePassword(lastPasswordUnlock: typed, wornSince: 1_800_000_600))      // taken off and put back on later
    #expect(!WatchPolicy.wornSincePassword(lastPasswordUnlock: nil, wornSince: 1_799_000_000))
}
