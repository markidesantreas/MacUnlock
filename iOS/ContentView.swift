import SwiftUI
import AVFoundation
import UnlockKit

struct ContentView: View {
    let model: PhoneModel

    var body: some View {
        NavigationStack {
            List {
                if model.macs.isEmpty { Text("No Macs paired yet. Pair one in Settings.").foregroundStyle(.secondary) }
                ForEach(model.macs) { mac in
                    Section { MacRow(model: model, mac: mac) }
                }
                if let e = model.error { Section("Error Log") { Text(e).foregroundStyle(.red) } }
            }
            .navigationTitle("MacUnlock")
            .toolbar { NavigationLink { SettingsView(model: model) } label: { Label("Settings", systemImage: "gearshape") } }
        }
    }
}

struct MacRow: View {
    let model: PhoneModel
    let mac: PairedMac

    var body: some View {
        let requested = model.pending?.mac.id == mac.id   // the Mac asked for approval: Unlock approves it
        let locked = requested ? true : model.macStates[mac.id]?.locked   // nil: state not known yet, so offer both
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "laptopcomputer").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mac.name).font(.headline)
                    HStack(spacing: 6) {
                        Circle().fill(model.connected ? .green : .secondary).frame(width: 8, height: 8)
                        Text(requested ? "Unlock requested" : statusText(locked)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            HStack(spacing: 12) {
                if locked != false {
                    Button { if requested { Task { await model.approve() } } else { model.requestUnlock(mac) } } label: {
                        Label("Unlock", systemImage: "lock.open.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                }
                if locked != true {
                    Button { model.lock(mac) } label: {
                        Label("Lock", systemImage: "lock.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
            }
            .labelStyle(.titleAndIcon).controlSize(.large).buttonBorderShape(.capsule)
        }
        .padding(.vertical, 6)
    }

    private func statusText(_ locked: Bool?) -> String {
        guard model.connected else { return model.status }
        switch locked { case true?: return "Connected · Locked"; case false?: return "Connected · Unlocked"; case nil: return "Connected" }
    }
}

struct SettingsView: View {
    @Bindable var model: PhoneModel
    @State private var showScanner = false

    var body: some View {
        Form {
            Section {
                Picker("Ask for Face ID again", selection: $model.faceIDReuse) {
                    Text("Every time").tag(0); Text("After 15 s").tag(15); Text("After 30 s").tag(30); Text("After 1 min").tag(60); Text("After 5 min").tag(300); Text("After 10 min").tag(600)
                }
            } footer: { Text("Within this time after a Face ID, unlocks are approved without asking again.") }
            Section {
                LabeledContent("Last Face ID") {
                    if let t = model.faceIDAt { Text(t, style: .relative) + Text(" ago") } else { Text("never") }
                }
                Button("Verify with Face ID now") { Task { await model.verifyFaceID() } }
            } header: { Text("Auto-unlock") } footer: { Text("Your Mac can auto-unlock only if Face ID passed recently. Turn it on in the Mac's menu.") }
            Section("Your Macs") {
                ForEach(model.macs) { Text($0.name) }
                    .onDelete { $0.map { model.macs[$0] }.forEach(model.remove) }
                Button("Pair a Mac", systemImage: "qrcode.viewfinder") { showScanner = true }
            }
            Section("Connection") {
                Text(model.status)
                if let r = model.rssi { LabeledContent("Signal to Mac", value: "\(r) dBm") }
            }
            if let e = model.error { Section("Error Log") { Text(e).foregroundStyle(.red) } }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $showScanner, onDismiss: { model.endPairing() }) { PairingSheet(model: model) }
    }
}

struct PairingSheet: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let f = model.pairing {
                    switch f.stage {
                    case .waitingForMac:
                        Text(f.code).font(.system(size: 48, design: .monospaced).bold())
                        ProgressView(); Text("Check that \(f.qr.macName) shows this code, confirm there, then enter its password there.").multilineTextAlignment(.center)
                    case .done:
                        Text("Paired with \(f.qr.macName).").font(.headline)
                        Button("Done") { dismiss() }
                    case .failed:
                        Text(f.message ?? "Pairing failed.").foregroundStyle(.red)
                        Button("Close") { dismiss() }
                    }
                } else {
                    Text("Scan the code on your Mac's MacUnlock menu").font(.headline)
                    QRScanner { model.beginPairing(scanned: $0) }.frame(height: 320).clipShape(.rect(cornerRadius: 12))
                    if let e = model.error { Text(e).foregroundStyle(.red) }
                }
            }
            .padding()
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController { ScannerController(onCode: onCode) }
    func updateUIViewController(_ vc: ScannerController, context: Context) {}
}

final class ScannerController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let onCode: (String) -> Void
    private var done = false

    init(onCode: @escaping (String) -> Void) { self.onCode = onCode; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill; layer.frame = view.bounds
        view.layer.addSublayer(layer)
        nonisolated(unsafe) let s = session   // startRunning blocks, so it must leave the main thread
        DispatchQueue.global().async { s.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.layer.sublayers?.first?.frame = view.bounds
    }

    func metadataOutput(_ o: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from c: AVCaptureConnection) {
        guard !done, let s = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        done = true; session.stopRunning(); onCode(s)
    }
}
