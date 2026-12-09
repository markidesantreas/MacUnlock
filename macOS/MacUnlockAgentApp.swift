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
