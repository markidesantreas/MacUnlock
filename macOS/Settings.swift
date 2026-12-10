import Foundation
import UnlockKit

enum LockDelay: Int, CaseIterable, Identifiable {
    case s30 = 30, m1 = 60, m5 = 300, m10 = 600
    var id: Int { rawValue }
    var label: String {
        switch self { case .s30: "30 s"; case .m1: "1 min"; case .m5: "5 min"; case .m10: "10 min" }
    }
}

enum FaceIDWindow: Int, CaseIterable, Identifiable {
    case m15 = 900, h1 = 3600, h4 = 14400
    var id: Int { rawValue }
    var label: String {
        switch self { case .m15: "15 min"; case .h1: "1 hour"; case .h4: "4 hours" }
    }
}

/// How long after a password (or phone) unlock the Garmin watch is accepted (D30). No "always".
enum WatchWindow: Int, CaseIterable, Identifiable {
    case h4 = 14400, h8 = 28800, h24 = 86400
    var id: Int { rawValue }
    var label: String {
        switch self { case .h4: "4 hours"; case .h8: "8 hours"; case .h24: "24 hours" }
    }
}

/// Per-Mac settings, kept in UserDefaults. Everything here is off or conservative by default.
@MainActor @Observable final class Settings {
    static let defaultNear = -65.0, defaultAway = -80.0
    private let d = UserDefaults.standard
    var onChange: () -> Void = {}

    var autoLockEnabled: Bool {
        didSet {
            d.set(autoLockEnabled, forKey: "autoLockEnabled")
            if !autoLockEnabled { autoUnlockEnabled = false }   // auto-unlock needs auto-lock to re-lock when you leave
            onChange()
        }
    }
    var lockDelay: LockDelay { didSet { d.set(lockDelay.rawValue, forKey: "lockDelay"); onChange() } }
    var autoUnlockEnabled: Bool { didSet { d.set(autoUnlockEnabled, forKey: "autoUnlockEnabled"); onChange() } }
    var faceIDWindow: FaceIDWindow { didSet { d.set(faceIDWindow.rawValue, forKey: "faceIDWindow"); onChange() } }
    /// Stops idle system sleep so Bluetooth keeps running and the phone can reach the Mac (D28). The display still sleeps and locks.
    var keepAwake: Bool { didSet { d.set(keepAwake, forKey: "keepAwake"); onChange() } }
    var watchWindow: WatchWindow { didSet { d.set(watchWindow.rawValue, forKey: "watchWindow"); onChange() } }
    /// The watch measures the Mac's advertisement from the wrist, so it gets its own threshold, apart from the phone's calibration (D31).
    var watchNearThreshold: Double { didSet { d.set(watchNearThreshold, forKey: "watchNearThreshold"); onChange() } }
    var nearThreshold: Double { didSet { d.set(nearThreshold, forKey: "nearThreshold"); onChange() } }
    var awayThreshold: Double { didSet { d.set(awayThreshold, forKey: "awayThreshold"); onChange() } }

    init() {
        autoLockEnabled = d.bool(forKey: "autoLockEnabled")
        lockDelay = LockDelay(rawValue: d.integer(forKey: "lockDelay")) ?? .m1
        autoUnlockEnabled = d.bool(forKey: "autoUnlockEnabled") && d.bool(forKey: "autoLockEnabled")
        faceIDWindow = FaceIDWindow(rawValue: d.integer(forKey: "faceIDWindow")) ?? .h1
        keepAwake = d.object(forKey: "keepAwake") as? Bool ?? true
        watchWindow = WatchWindow(rawValue: d.integer(forKey: "watchWindow")) ?? .h8
        watchNearThreshold = d.object(forKey: "watchNearThreshold") as? Double ?? -75   // shortcut: a guess; tune from the dBm the watch shows (T43, T48)
        nearThreshold = d.object(forKey: "nearThreshold") as? Double ?? Self.defaultNear
        awayThreshold = d.object(forKey: "awayThreshold") as? Double ?? Self.defaultAway
    }

    var config: ProximityConfig {
        ProximityConfig(near: nearThreshold, away: awayThreshold, lockDelay: TimeInterval(lockDelay.rawValue))
    }

    func resetDistances() { nearThreshold = Self.defaultNear; awayThreshold = Self.defaultAway }
}
