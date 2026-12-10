import AppKit
import ApplicationServices
import IOKit.pwr_mgt
import os

/// Observes lock state and wake events.
@MainActor final class LockMonitor {
    var onLocked: () -> Void = {}
    var onUnlocked: () -> Void = {}
    var onWake: () -> Void = {}

    init() {
        let dc = DistributedNotificationCenter.default()
        dc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onLocked() }
        }
        dc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onUnlocked() }
        }
        let wc = NSWorkspace.shared.notificationCenter
        // Borrowed from BLEUnlock: a menu-bar (accessory) app may not get Bluetooth back reliably after system sleep,
        // so become a regular app while asleep (Dock icon, screen is off anyway) and go back a second after waking.
        wc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.regular) }
        }
        wc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = NSApp.setActivationPolicy(.accessory) }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onWake() }
            }
        }
    }

    /// Ground truth, rather than trusting the notification order.
    static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}

/// Locks and unlocks the screen. Unlock types the stored password (spike S1 proves this on the current macOS).
@MainActor enum ScreenController {
    private static let log = Logger(subsystem: "com.macunlock", category: "screen")

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Puts the display to sleep; with "require password immediately" this locks the screen.
    static func lock() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        do { try p.run() } catch { log.error("lock failed: \(error.localizedDescription, privacy: .public)") }
    }

    static func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("MacUnlock approval" as CFString, kIOPMUserActiveLocal, &id)
    }

    enum UnlockFailure: Error { case notLocked, noAccessibility, noPassword }

    static func unlock() async throws {
        guard LockMonitor.isLocked else { throw UnlockFailure.notLocked }
        guard hasAccessibility else { throw UnlockFailure.noAccessibility }
        guard let password = try PasswordStore.read() else { throw UnlockFailure.noPassword }
        wakeDisplay()
        try await Task.sleep(for: .milliseconds(700))
        for ch in password { type(String(ch)); try await Task.sleep(for: .milliseconds(15)) }
        press(keyCode: 36)   // Return
    }

    private static func type(_ s: String) {
        let utf16 = Array(s.utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            e?.post(tap: .cghidEventTap)
        }
    }

    private static func press(keyCode: CGKeyCode) {
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)?.post(tap: .cghidEventTap) }
    }
}
