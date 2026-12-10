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

        Window("Pair a Garmin watch", id: "pair-watch") {
            WatchPairingView(agent: agent)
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
                HStack {
                    TextField("Name", text: Binding(get: { d.name }, set: { agent.rename(d, to: $0) })).textFieldStyle(.plain)
                    Spacer(); Button("Remove") { agent.remove(d) }.buttonStyle(.link)
                }
            }
            ForEach(agent.watches) { w in
                HStack {
                    Image(systemName: "applewatch.side.right").foregroundStyle(.secondary)
                    TextField("Name", text: Binding(get: { w.name }, set: { agent.renameWatch(w, to: $0) })).textFieldStyle(.plain)
                    Spacer(); Button("Remove") { agent.removeWatch(w) }.buttonStyle(.link)
                }
            }
            if !agent.watches.isEmpty { Text(agent.watchWindowSummary).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Pair new device…") { openWindow(id: "pair"); NSApp.activate(ignoringOtherApps: true); agent.startPairing() }
                Button("Pair Garmin watch…") { openWindow(id: "pair-watch"); NSApp.activate(ignoringOtherApps: true); agent.startWatchPairing() }
            }
            Divider()
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .fixedSize(horizontal: false, vertical: true)   // let long text wrap instead of truncating in the menu window
        .padding().frame(width: 340)
    }
}

struct PairingView: View {
    let agent: Agent
    @State private var password = ""
    @State private var deviceName = ""

    var body: some View {
        VStack(spacing: 14) {
            if let p = agent.pairing {
                switch p.stage {
                case .waitingForPhone:
                    Text("Scan with the MacUnlock app on your iPhone or iPad").font(.headline)
                    if let img = QRImage.make((try? p.qr.encoded()) ?? "") { Image(nsImage: img).interpolation(.none).resizable().frame(width: 240, height: 240) }
                case .confirmCode:
                    Text("Does your phone show this code?").font(.headline)
                    Text(p.code ?? "").font(.system(size: 44, design: .monospaced).bold())
                    HStack { Button("No, cancel") { agent.cancelPairing() }; Button("Yes, it matches") { agent.codeMatches() }.keyboardShortcut(.defaultAction) }
                case .password:
                    Text("Finish pairing").font(.headline)
                    Form {
                        TextField("Device name", text: $deviceName, prompt: Text("e.g. iPad"))
                        SecureField("Mac login password", text: $password)
                    }
                    .frame(width: 290)
                    .onAppear { deviceName = p.request?.deviceName ?? "" }   // the name the connecting device sent
                    Text("The password is stored only in this Mac's Keychain and never leaves it.").font(.caption).foregroundStyle(.secondary)
                    if let e = p.error { Text(e).foregroundStyle(.red).font(.caption) }
                    HStack {
                        Button("Cancel") { agent.cancelPairing() }
                        Button("Pair") { agent.submitPassword(password, deviceName: deviceName); password = "" }.keyboardShortcut(.defaultAction)
                            .disabled(deviceName.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                    }
                }
            } else {
                Text("Done. You can close this window.")
                Button("Pair another device") { agent.startPairing() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 340).frame(minHeight: 320)
        .onDisappear { agent.cancelPairing() }
    }
}

struct WatchPairingView: View {
    let agent: Agent
    @State private var password = ""
    @State private var name = "Garmin fēnix 8"

    var body: some View {
        VStack(spacing: 14) {
            if let p = agent.watchPairing {
                switch p.stage {
                case .waitingForWatch:
                    Text("Open MacUnlock on your Garmin watch and choose Pair").font(.headline).multilineTextAlignment(.center)
                    ProgressView()
                    Text("Keep the watch close to this Mac.").font(.caption).foregroundStyle(.secondary)
                case .confirmCode:
                    Text("Does your watch show this code?").font(.headline)
                    Text(p.code ?? "").font(.system(size: 44, design: .monospaced).bold())
                    HStack { Button("No, cancel") { agent.cancelWatchPairing() }; Button("Yes, it matches") { agent.watchCodeMatches() }.keyboardShortcut(.defaultAction) }
                case .password:
                    Text("Finish pairing").font(.headline)
                    Form {
                        TextField("Watch name", text: $name)
                        SecureField("Mac login password", text: $password)
                    }
                    .frame(width: 290)
                    Text("The password is stored only in this Mac's Keychain and never leaves it. Turn on the watch passcode (Settings → Security on the watch) so a watch taken off your wrist can't be used.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let e = p.error { Text(e).foregroundStyle(.red).font(.caption) }
                    HStack {
                        Button("Cancel") { agent.cancelWatchPairing() }
                        Button("Pair") { agent.submitWatchPassword(password, name: name); password = "" }.keyboardShortcut(.defaultAction)
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                    }
                }
            } else {
                Text("Done. You can close this window.")
                Button("Pair another watch") { agent.startWatchPairing() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 340).frame(minHeight: 260)
        .onDisappear { agent.cancelWatchPairing() }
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
            Toggle("Keep this Mac reachable while idle", isOn: $s.keepAwake)
            Text("Stops the Mac from sleeping so your phone can unlock it at any time. The screen still turns off and locks. Uses more power.")
                .font(.caption).foregroundStyle(.secondary)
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
            if !agent.watches.isEmpty {
                Picker("Accept the watch for", selection: $s.watchWindow) {
                    ForEach(WatchWindow.allCases) { Text($0.label).tag($0) }
                }
                Text("After you type the Mac password. Watch unlocks don't extend it; after a restart the password is needed once.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Watch counts as near at", selection: $s.watchNearThreshold) {
                    ForEach([-60.0, -65, -70, -75, -80, -85], id: \.self) { Text("≥ \(Int($0)) dBm").tag($0) }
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
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 360).frame(minHeight: 220)
        .onDisappear { agent.endCalibration() }
    }
}
