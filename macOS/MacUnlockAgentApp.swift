import SwiftUI
import CoreImage.CIFilterBuiltins
import ServiceManagement
import UnlockKit

@main struct MacUnlockAgentApp: App {
    @State private var agent = Agent()

    var body: some Scene {
        MenuBarExtra("MacUnlock", systemImage: "lock.open") {
            MenuView(agent: agent)
        }
        .menuBarExtraStyle(.window)

        Window("Pair a device", id: "pair") {
            PairingView(agent: agent)
        }
        .windowResizability(.contentSize)

        Window("Calibrate distance", id: "calibrate") {
            CalibrationView(agent: agent)
        }
        .windowResizability(.contentSize)
    }
}

struct MenuView: View {
    let agent: Agent
    @Environment(\.openWindow) private var openWindow
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(agent.status).font(.headline)
            if let e = agent.startupError { Text(e).foregroundStyle(.red).font(.caption) }
            if !ScreenController.hasAccessibility {
                Button("Grant Accessibility (needed to unlock)") { ScreenController.requestAccessibility() }
            }
            Text(agent.proximitySummary).font(.caption).foregroundStyle(.secondary)
            Divider()
            SettingsSection(agent: agent)
            Divider()
            Text("Paired devices").font(.subheadline).foregroundStyle(.secondary)
            if agent.devices.isEmpty { Text("None yet").font(.caption) }
            ForEach(agent.devices) { d in
                HStack { Text(d.name); Spacer(); Button("Remove") { agent.remove(d) }.buttonStyle(.link) }
            }
            Button("Pair new device…") { openWindow(id: "pair"); NSApp.activate(ignoringOtherApps: true); agent.startPairing() }
            Divider()
            Text("Recent activity").font(.subheadline).foregroundStyle(.secondary)
            ForEach(agent.audit.recent.suffix(8).reversed()) { e in
                Text("\(e.date.formatted(date: .omitted, time: .standard))  \(e.text)").font(.caption).lineLimit(2)
            }
            Divider()
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding().frame(width: 340)
    }
}

struct PairingView: View {
    let agent: Agent
    @State private var password = ""
    @State private var deviceName = "iPhone"

    var body: some View {
        VStack(spacing: 14) {
            if let p = agent.pairing {
                switch p.stage {
                case .waitingForPhone:
                    Text("Scan with the MacUnlock app on your iPhone").font(.headline)
                    if let img = QRImage.make((try? p.qr.encoded()) ?? "") { Image(nsImage: img).interpolation(.none).resizable().frame(width: 240, height: 240) }
                case .confirmCode:
                    Text("Does your phone show this code?").font(.headline)
                    Text(p.code ?? "").font(.system(size: 44, design: .monospaced).bold())
                    HStack { Button("No, cancel") { agent.cancelPairing() }; Button("Yes, it matches") { agent.codeMatches() }.keyboardShortcut(.defaultAction) }
                case .password:
                    Text("Enter this Mac's login password").font(.headline)
                    Text("It is stored only in this Mac's Keychain and never leaves it.").font(.caption).foregroundStyle(.secondary)
                    SecureField("Password", text: $password).frame(width: 240)
                    TextField("Name for this device", text: $deviceName).frame(width: 240)
                    if let e = p.error { Text(e).foregroundStyle(.red).font(.caption) }
                    HStack {
                        Button("Cancel") { agent.cancelPairing() }
                        Button("Pair") { agent.submitPassword(password, deviceName: deviceName); password = "" }.keyboardShortcut(.defaultAction)
                    }
                }
            } else {
                Text("Done. You can close this window.")
                Button("Pair another device") { agent.startPairing() }
            }
        }
        .padding(24).frame(minWidth: 340, minHeight: 320)
        .onDisappear { agent.cancelPairing() }
    }
}

enum QRImage {
    static func make(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: .init(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size); img.addRepresentation(rep); return img
    }
}

struct SettingsSection: View {
    let agent: Agent
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var s = agent.settings
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Auto-lock when my phone leaves", isOn: $s.autoLockEnabled)
            if s.autoLockEnabled {
                Picker("Lock after", selection: $s.lockDelay) {
                    ForEach(LockDelay.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Counts from when the phone is out of range or disconnected.").font(.caption).foregroundStyle(.secondary)
                Toggle("Auto-unlock when my phone is near (advanced)", isOn: $s.autoUnlockEnabled)
                if s.autoUnlockEnabled {
                    Picker("Face ID needed within", selection: $s.faceIDWindow) {
                        ForEach(FaceIDWindow.allCases) { Text($0.label).tag($0) }
                    }
                    Text("Unlocks when you wake this Mac with the phone unlocked, nearby, and Face ID passed recently. Anyone who wakes the Mac while your unlocked phone is near can get in.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            HStack {
                Text("Near ≥ \(Int(s.nearThreshold)) dBm · away ≤ \(Int(s.awayThreshold)) dBm").font(.caption)
                Spacer()
                Button("Calibrate…") { agent.startCalibration(); openWindow(id: "calibrate"); NSApp.activate(ignoringOtherApps: true) }.buttonStyle(.link)
                Button("Reset") { s.resetDistances() }.buttonStyle(.link)
            }
        }
    }
}

struct CalibrationView: View {
    let agent: Agent

    var body: some View {
        VStack(spacing: 14) {
            Text("Calibrate distance").font(.headline)
            Text("Keep the MacUnlock app open and unlocked on your phone.").font(.caption).foregroundStyle(.secondary)
            if let c = agent.calibration {
                switch c.stage {
                case .intro:
                    Text("1. Hold your phone where you usually sit at this Mac.")
                    Button("Measure (8 s)") { Task { await agent.measureCalibrationStep() } }.keyboardShortcut(.defaultAction)
                case .measuringDesk, .measuringAway: ProgressView("Measuring…")
                case .midway:
                    Text("2. Walk to where the Mac should lock, then measure.")
                    Button("Measure (8 s)") { Task { await agent.measureCalibrationStep() } }.keyboardShortcut(.defaultAction)
                case .done:
                    Text(c.message ?? "").font(.callout)
                    Button("Done") { agent.endCalibration() }
                case .failed:
                    Text(c.message ?? "Failed").foregroundStyle(.red)
                    Button("Start over") { agent.startCalibration() }
                }
            } else {
                Button("Start") { agent.startCalibration() }
            }
        }
        .padding(24).frame(width: 360, height: 220)
        .onDisappear { agent.endCalibration() }
    }
}
