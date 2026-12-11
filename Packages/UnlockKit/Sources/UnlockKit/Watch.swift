import Foundation
import CryptoKit

/// Garmin watch protocol (D30, docs/GARMIN.md). Fixed binary frames, because the watch (Monkey C) has no
/// signing and no JSON for bytes. The watch proves itself with HMAC-SHA256 over a secret agreed by ECDH at pairing.
/// Every frame starts with `version, kind`. Frames travel inside `Chunker` framing on the watch characteristics.
public enum Watch {
    public static let version: UInt8 = 1
    public static let challengeLifetime: TimeInterval = 15

    public enum Kind: UInt8, Sendable {
        case hello = 0x01, challenge = 0x02, proof = 0x03, result = 0x04
        case pairHello = 0x10, pairReply = 0x11, pairDone = 0x12
    }

    /// Shown on the watch. Unauthenticated (display only): a forged result can only show the wrong text.
    public enum Result: UInt8, Sendable {
        case unlocked = 0, locked, passwordNeeded, rejected, lockedOut, tooFar, notLocked, failed, unknownWatch
        case takenOff   // the watch came off the wrist after the last password unlock (D32)
    }

    public enum WatchAction: UInt8, Sendable { case unlock = 1, lock = 2 }

    public static func kind(of frame: Data) -> Kind? {
        let f = Data(frame)
        guard f.count >= 2, f[0] == version else { return nil }
        return Kind(rawValue: f[1])
    }

    /// Watch -> Mac: "send me a challenge for this action".
    public struct Hello: Equatable, Sendable {
        public var watchID: UUID
        public var action: WatchAction
        public init(watchID: UUID, action: WatchAction) { self.watchID = watchID; self.action = action }
        public var encoded: Data { header(.hello) + bytes(watchID) + Data([action.rawValue]) }
        public init(_ frame: Data) throws {
            let f = try body(frame, .hello, count: 17)
            guard let a = WatchAction(rawValue: f[16]) else { throw UnlockError.malformed }
            watchID = uuid(f.prefix(16)); action = a
        }
    }

    /// Mac -> watch. The watch HMACs these exact bytes; the Mac keeps them until they expire.
    public struct Challenge: Equatable, Sendable {
        public var macID: UUID
        public var watchID: UUID
        public var action: WatchAction
        public var nonce: Data      // 16 random bytes
        public var expiresAt: UInt32   // Unix seconds

        public init(macID: UUID, watchID: UUID, action: WatchAction, nonce: Data, expiresAt: UInt32) {
            self.macID = macID; self.watchID = watchID; self.action = action; self.nonce = nonce; self.expiresAt = expiresAt
        }
        public static func make(macID: UUID, watchID: UUID, action: WatchAction, now: Date = Date()) -> Challenge {
            Challenge(macID: macID, watchID: watchID, action: action, nonce: Data(randomNonce().prefix(16)),
                      expiresAt: UInt32(now.addingTimeInterval(challengeLifetime).timeIntervalSince1970))
        }
        public var encoded: Data {
            header(.challenge) + bytes(macID) + bytes(watchID) + Data([action.rawValue]) + nonce
                + withUnsafeBytes(of: expiresAt.bigEndian) { Data($0) }
        }
        public init(_ frame: Data) throws {
            let f = try body(frame, .challenge, count: 53)
            guard let a = WatchAction(rawValue: f[32]) else { throw UnlockError.malformed }
            macID = uuid(f.prefix(16)); watchID = uuid(f.dropFirst(16).prefix(16)); action = a
            nonce = Data(f.dropFirst(33).prefix(16))
            expiresAt = f.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
    }

    /// Watch -> Mac. `mac = HMAC(secret, challenge frame || rssi || wornSince)`. RSSI is what the watch measured
    /// from the Mac's advertisement; the Mac can't measure a central's signal itself (D31). `wornSince` (Unix seconds)
    /// is when the watch's heart-rate history last shows it going onto a wrist (D32).
    public struct Proof: Equatable, Sendable {
        public var watchID: UUID
        public var rssi: Int8
        public var wornSince: UInt32
        public var mac: Data
        public init(watchID: UUID, rssi: Int8, wornSince: UInt32, mac: Data) {
            self.watchID = watchID; self.rssi = rssi; self.wornSince = wornSince; self.mac = mac
        }
        public var encoded: Data { header(.proof) + bytes(watchID) + Self.tail(rssi, wornSince) + mac }
        public init(_ frame: Data) throws {
            let f = try body(frame, .proof, count: 53)
            watchID = uuid(f.prefix(16)); rssi = Int8(bitPattern: f[16])
            wornSince = f.dropFirst(17).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            mac = Data(f.suffix(32))
        }
        public static func make(challenge: Data, rssi: Int8, wornSince: UInt32, watchID: UUID, secret: Data) -> Proof {
            Proof(watchID: watchID, rssi: rssi, wornSince: wornSince,
                  mac: Data(HMAC<SHA256>.authenticationCode(for: challenge + tail(rssi, wornSince), using: SymmetricKey(data: secret))))
        }
        /// The signed bytes after the challenge: rssi, then wornSince big-endian.
        static func tail(_ rssi: Int8, _ wornSince: UInt32) -> Data {
            Data([UInt8(bitPattern: rssi)]) + withUnsafeBytes(of: wornSince.bigEndian) { Data($0) }
        }
    }

    public static func result(_ r: Result) -> Data { header(.result) + Data([r.rawValue]) }
    public static func decodeResult(_ frame: Data) throws -> Result {
        let f = try body(frame, .result, count: 1)
        guard let r = Result(rawValue: f[0]) else { throw UnlockError.malformed }
        return r
    }

    /// Pairing frames. Public keys travel in Garmin's native format: X and Y, each 32 bytes little-endian.
    public struct PairKey: Equatable, Sendable {
        public var kind: Kind      // .pairHello (watch) or .pairReply (Mac)
        public var id: UUID        // watchID or macID
        public var garminKey: Data // 64 bytes
        public init(kind: Kind, id: UUID, garminKey: Data) { self.kind = kind; self.id = id; self.garminKey = garminKey }
        public var encoded: Data { header(kind) + bytes(id) + garminKey }
        public init(_ frame: Data, kind: Kind) throws {
            let f = try body(frame, kind, count: 80)
            self.kind = kind; id = uuid(f.prefix(16)); garminKey = Data(f.suffix(64))
        }
    }

    public static func pairDone(secret: Data) -> Data { header(.pairDone) + pairedTag(secret: secret) }

    // MARK: Pairing maths (both sides compute the same values)

    /// Garmin keys and secrets are little-endian (checked in the Connect IQ simulator, docs/GARMIN.md G3).
    /// Reversing each 32-byte half converts between Garmin's format and CryptoKit's raw (big-endian) format, both ways.
    public static func swapHalves(_ key: Data) -> Data {
        let k = Data(key)
        return Data(k.prefix(32).reversed()) + Data(k.dropFirst(32).reversed())
    }

    public static func secret(sharedBE: Data, macID: UUID, watchID: UUID) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("macunlock-garmin-v1".utf8) + bytes(macID) + bytes(watchID),
                                             using: SymmetricKey(data: sharedBE)))
    }

    /// 6-digit code shown on both screens. Keys in big-endian raw form, Mac first.
    public static func code(macKeyBE: Data, watchKeyBE: Data) -> String {
        let d = Array(SHA256.hash(data: Data("macunlock-garmin-code-v1".utf8) + macKeyBE + watchKeyBE))
        let n = d.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06u", n)
    }

    public static func pairedTag(secret: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("macunlock-garmin-paired".utf8), using: SymmetricKey(data: secret)))
    }

    /// Mac side of pairing: one fresh key per pairing attempt.
    public struct MacPairing {
        public let privateKey: P256.KeyAgreement.PrivateKey
        public init(privateKey: P256.KeyAgreement.PrivateKey = .init()) { self.privateKey = privateKey }

        public func reply(macID: UUID) -> Data {
            PairKey(kind: .pairReply, id: macID, garminKey: swapHalves(privateKey.publicKey.rawRepresentation)).encoded
        }

        /// Validates the watch's key and derives the shared secret and the code.
        public func accept(_ hello: PairKey, macID: UUID) throws -> (secret: Data, code: String) {
            guard hello.kind == .pairHello,
                  let watchKey = try? P256.KeyAgreement.PublicKey(rawRepresentation: swapHalves(hello.garminKey)),
                  let shared = try? privateKey.sharedSecretFromKeyAgreement(with: watchKey).withUnsafeBytes({ Data($0) })
            else { throw UnlockError.malformed }
            return (secret(sharedBE: shared, macID: macID, watchID: hello.id),
                    code(macKeyBE: privateKey.publicKey.rawRepresentation, watchKeyBE: watchKey.rawRepresentation))
        }
    }

    // MARK: Helpers

    static func header(_ k: Kind) -> Data { Data([version, k.rawValue]) }
    static func bytes(_ u: UUID) -> Data { withUnsafeBytes(of: u.uuid) { Data($0) } }
    static func uuid(_ d: Data) -> UUID {
        let b = Array(d)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
    /// Checks version, kind and exact length; returns the bytes after the header, re-based to index 0.
    static func body(_ frame: Data, _ kind: Kind, count: Int) throws -> Data {
        let f = Data(frame)
        guard f.count == 2 + count, f[0] == version, f[1] == kind.rawValue else { throw UnlockError.malformed }
        return Data(f.dropFirst(2))
    }
}

/// When the Mac accepts the watch (D30): within `window` of the last password (or phone) unlock.
/// `lastPasswordUnlock` is kept in memory only, so after a restart it is nil and the watch is refused.
public enum WatchPolicy {
    public static func windowOpen(lastPasswordUnlock: Date?, window: TimeInterval, now: Date = Date()) -> Bool {
        guard let last = lastPasswordUnlock, last <= now.addingTimeInterval(ReplayGuard.clockSkew) else { return false }
        return now.timeIntervalSince(last) < window
    }

    /// The watch must have stayed on the wrist since the password was typed (D32): its last heart-rate gap ended
    /// before `lastPasswordUnlock`. 60 s allows for the watch and Mac clocks differing.
    public static func wornSincePassword(lastPasswordUnlock: Date?, wornSince: UInt32) -> Bool {
        guard let last = lastPasswordUnlock else { return false }
        return last.timeIntervalSince1970 + 60 >= Double(wornSince)
    }
}

public extension Verify {
    /// Mac side: check a watch proof against the challenge frame the Mac issued (kept by the Mac, single use).
    /// Constant-time HMAC compare. Returns the RSSI the watch reported, for the caller's distance check.
    static func watchProof(_ frame: Data, issued: Data, secret: Data, now: Date = Date()) throws -> Watch.Proof {
        let p = try Watch.Proof(frame)
        let c = try Watch.Challenge(issued)
        guard p.watchID == c.watchID else { throw UnlockError.unexpectedParty }
        guard now.timeIntervalSince1970 < Double(c.expiresAt) else { throw UnlockError.expired }
        guard HMAC<SHA256>.isValidAuthenticationCode(p.mac, authenticating: Data(issued) + Watch.Proof.tail(p.rssi, p.wornSince),
                                                     using: SymmetricKey(data: secret))
        else { throw UnlockError.badSignature }
        return p
    }
}
