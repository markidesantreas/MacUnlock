import Foundation
import CryptoKit

/// Remembers nonces so a signed message works once. Wrap in an actor/lock at the call site.
public struct ReplayGuard: Sendable {
    public static let clockSkew: TimeInterval = 5
    private var seen: [Data: Date] = [:]   // nonce -> expiry
    public init() {}

    /// Accepts a (nonce, window) once. Throws if expired, from the future, or already seen.
    public mutating func accept(nonce: Data, issuedAt: Date, expiresAt: Date, now: Date = Date()) throws {
        seen = seen.filter { $0.value > now }
        guard now < expiresAt else { throw UnlockError.expired }
        guard issuedAt <= now.addingTimeInterval(Self.clockSkew),
              expiresAt <= issuedAt.addingTimeInterval(Challenge.lifetime * 2) else { throw UnlockError.notYetValid }
        guard seen[nonce] == nil else { throw UnlockError.replayed }
        seen[nonce] = expiresAt
    }
}

public extension Challenge {
    /// Digest the phone signs over (via Approval.challengeDigest). Computed over the exact payload bytes.
    static func digest(of envelope: Envelope) -> Data { Data(SHA256.hash(data: envelope.payload)) }
}

public enum Verify {
    /// Phone side: check a challenge really comes from the paired Mac and is meant for this phone.
    public static func challenge(_ env: Envelope, macKey: P256.Signing.PublicKey, macID: UUID,
                                 deviceID: UUID, now: Date = Date()) throws -> Challenge {
        let c = try env.open(Challenge.self, signedBy: macKey)
        guard c.macID == macID, c.deviceID == deviceID else { throw UnlockError.unexpectedParty }
        guard now < c.expiresAt else { throw UnlockError.expired }
        return c
    }

    /// Mac side: check an approval against the challenge it issued. Consumes the nonce, so a replay fails.
    /// `issued` is the envelope the Mac sent; the Mac must remember it until it expires.
    public static func approval(_ env: Envelope, issued: Envelope, macKey: P256.Signing.PublicKey,
                                phoneApprovalKey: P256.Signing.PublicKey, guard replay: inout ReplayGuard,
                                now: Date = Date()) throws -> Approval {
        let a = try env.open(Approval.self, signedBy: phoneApprovalKey)
        let c = try issued.open(Challenge.self, signedBy: macKey)
        guard c.action == .unlock else { throw UnlockError.wrongMessageType }
        guard a.macID == c.macID, a.deviceID == c.deviceID else { throw UnlockError.unexpectedParty }
        guard a.challengeDigest == Challenge.digest(of: issued) else { throw UnlockError.digestMismatch }
        try replay.accept(nonce: c.nonce, issuedAt: c.issuedAt, expiresAt: c.expiresAt, now: now)
        return a
    }

    /// Mac side: lock commands are signed by the phone presence key and carry their own nonce.
    public static func lockCommand(_ env: Envelope, macID: UUID, deviceID: UUID,
                                   phonePresenceKey: P256.Signing.PublicKey,
                                   guard replay: inout ReplayGuard, now: Date = Date()) throws -> LockCommand {
        let l = try env.open(LockCommand.self, signedBy: phonePresenceKey)
        guard l.macID == macID, l.deviceID == deviceID else { throw UnlockError.unexpectedParty }
        try replay.accept(nonce: l.nonce, issuedAt: l.issuedAt, expiresAt: l.expiresAt, now: now)
        return l
    }

    /// Mac side: a manual "unlock me" request. Only starts a challenge; approval still needs Face ID.
    public static func unlockRequest(_ env: Envelope, macID: UUID, deviceID: UUID,
                                     phonePresenceKey: P256.Signing.PublicKey,
                                     guard replay: inout ReplayGuard, now: Date = Date()) throws -> UnlockRequest {
        let r = try env.open(UnlockRequest.self, signedBy: phonePresenceKey)
        guard r.macID == macID, r.deviceID == deviceID else { throw UnlockError.unexpectedParty }
        try replay.accept(nonce: r.nonce, issuedAt: r.issuedAt, expiresAt: r.expiresAt, now: now)
        return r
    }

    /// Phone side: a lock-state update from a paired Mac. No nonce: the caller keeps the newest `issuedAt`
    /// per Mac and drops older ones, so a replay can't roll the shown state back.
    public static func macState(_ env: Envelope, macKey: P256.Signing.PublicKey, macID: UUID,
                                deviceID: UUID, now: Date = Date()) throws -> MacState {
        let m = try env.open(MacState.self, signedBy: macKey)
        guard m.macID == macID, m.deviceID == deviceID else { throw UnlockError.unexpectedParty }
        guard now < m.expiresAt else { throw UnlockError.expired }
        return m
    }
}
