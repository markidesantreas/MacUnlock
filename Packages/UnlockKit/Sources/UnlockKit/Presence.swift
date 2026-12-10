import Foundation
import CryptoKit

/// Phone -> Mac every few seconds while it can sign (phone unlocked). Signed by the presence key.
/// `rssi` is the phone's smoothed signal strength to this Mac; `faceIDAt` is when the user last passed Face ID in the app.
public struct PresenceReport: WireMessage {
    public static let type = MessageType.presenceReport
    public static let lifetime: TimeInterval = 10
    public var macID: UUID
    public var deviceID: UUID
    public var rssi: Int
    public var faceIDAt: Date?
    public var nonce: Data
    public var issuedAt: Date
    public var expiresAt: Date

    public init(macID: UUID, deviceID: UUID, rssi: Int, faceIDAt: Date?, nonce: Data, issuedAt: Date, expiresAt: Date) {
        self.macID = macID; self.deviceID = deviceID; self.rssi = rssi; self.faceIDAt = faceIDAt
        self.nonce = nonce; self.issuedAt = issuedAt; self.expiresAt = expiresAt
    }

    public static func make(macID: UUID, deviceID: UUID, rssi: Int, faceIDAt: Date?, now: Date = Date()) -> PresenceReport {
        PresenceReport(macID: macID, deviceID: deviceID, rssi: rssi, faceIDAt: faceIDAt, nonce: randomNonce(),
                       issuedAt: now, expiresAt: now.addingTimeInterval(lifetime))
    }
}

public extension Verify {
    /// Mac side: a presence report is only believed if signed by the paired phone's presence key, fresh, and unseen.
    static func presence(_ env: Envelope, macID: UUID, deviceID: UUID, phonePresenceKey: P256.Signing.PublicKey,
                         guard replay: inout ReplayGuard, now: Date = Date()) throws -> PresenceReport {
        let r = try env.open(PresenceReport.self, signedBy: phonePresenceKey)
        guard r.macID == macID, r.deviceID == deviceID else { throw UnlockError.unexpectedParty }
        try replay.accept(nonce: r.nonce, issuedAt: r.issuedAt, expiresAt: r.expiresAt, now: now)
        return r
    }

    /// Auto-unlock guardrail: Face ID must have passed recently (and not be dated in the future).
    static func faceIDIsRecent(_ faceIDAt: Date?, window: TimeInterval, now: Date = Date()) -> Bool {
        guard let t = faceIDAt else { return false }
        return t <= now.addingTimeInterval(ReplayGuard.clockSkew) && now.timeIntervalSince(t) <= window
    }
}

/// Exponential moving average; RSSI jumps around by 10 dB or more between samples.
public struct RSSISmoother: Sendable {
    public let alpha: Double
    public private(set) var value: Double?
    public init(alpha: Double = 0.3) { self.alpha = alpha }
    @discardableResult public mutating func add(_ sample: Double) -> Double {
        let v = value.map { $0 + alpha * (sample - $0) } ?? sample
        value = v; return v
    }
    public mutating func reset() { value = nil }
}

public enum Proximity: Sendable, Equatable { case unknown, near, away }

public struct ProximityConfig: Sendable, Equatable {
    /// Signal at or above this counts as near (dBm). Must be higher than `away` so the two form a hysteresis band.
    public var near: Double
    /// Signal at or below this counts as away.
    public var away: Double
    /// How long the phone must stay away (or disconnected) before the Mac locks.
    public var lockDelay: TimeInterval
    public init(near: Double = -65, away: Double = -80, lockDelay: TimeInterval = 60) {
        self.near = near; self.away = away; self.lockDelay = lockDelay
    }
}

/// Per-phone proximity state with hysteresis. Pure logic: the Mac feeds it facts once a second or on events.
/// - `connected`: the phone has an authenticated Bluetooth link.
/// - `rssi`: latest fresh signed reading, or nil when none (e.g. the phone is locked and cannot sign).
///   A connected phone without readings counts as near: it can only stay linked by being in range.
public struct ProximityTracker: Sendable, Equatable {
    public private(set) var state = Proximity.unknown
    public private(set) var awaySince: Date?
    private var armed = false   // seen near since the last auto-lock, so a manual unlock while away isn't undone

    public init() {}

    /// Returns true when the phone just came back from away to near (the "approach" event).
    @discardableResult
    public mutating func update(connected: Bool, rssi: Double?, config: ProximityConfig, now: Date) -> Bool {
        let before = state
        if !connected {
            if state != .away { state = .away; awaySince = now; awayFromLinkLoss = true }
        } else if let r = rssi {
            switch state {
            case .unknown: state = r <= config.away ? .away : .near; if state == .away { awaySince = now; awayFromLinkLoss = false }
            case .near where r <= config.away: state = .away; awaySince = now; awayFromLinkLoss = false
            case .away where r >= config.near: state = .near
            default: break
            }
        } else if state == .unknown || (state == .away && awayFromLinkLoss) {
            state = .near   // link is back but the phone can't sign readings (locked): it must be in range
        }
        if state != .away { awaySince = nil }
        if state == .near { armed = true }
        return before == .away && state == .near
    }
    private var awayFromLinkLoss = false

    public func shouldLock(config: ProximityConfig, now: Date) -> Bool {
        state == .away && armed && awaySince.map { now.timeIntervalSince($0) >= config.lockDelay } == true
    }

    /// Call after locking. No further auto-lock until the phone has been near again.
    public mutating func didLock() { armed = false }
}
