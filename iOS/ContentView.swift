import SwiftUI
import AVFoundation
import UnlockKit

struct ContentView: View {
    let model: PhoneModel
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(model.status)
                    if let r = model.rssi { LabeledContent("Signal to Mac", value: "\(r) dBm") }
                    LabeledContent("Face ID for auto-unlock") {
                        if let t = model.faceIDAt { Text(t, style: .relative).foregroundStyle(.secondary) + Text(" ago").foregroundStyle(.secondary) }
                        else { Text("never").foregroundStyle(.secondary) }
                    }
                    Button("Verify with Face ID now") { Task { await model.verifyFaceID() } }
                }
                if let p = model.pending {
                    Section("Unlock request") {
                        Text("Unlock \(p.mac.name)?")
                        HStack {
                            Button("Approve with Face ID") { Task { await model.approve() } }.buttonStyle(.borderedProminent)
                            Button("Deny", role: .cancel) { model.deny() }.buttonStyle(.bordered)
                        }
                    }
                }
                Section("Your Macs") {
                    if model.macs.isEmpty { Text("No Macs paired yet.").foregroundStyle(.secondary) }
                    ForEach(model.macs) { mac in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(mac.name).font(.headline)
                            HStack {
                                Button("Lock") { model.lock(mac) }.buttonStyle(.bordered)
                                Button("Unlock") { model.requestUnlock(mac) }.buttonStyle(.bordered)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { model.remove(mac) } }
                    }
                }
                if let e = model.error { Section { Text(e).foregroundStyle(.red) } }
            }
            .navigationTitle("MacUnlock")
            .toolbar { Button("Pair a Mac", systemImage: "qrcode.viewfinder") { showScanner = true } }
            .sheet(isPresented: $showScanner, onDismiss: { model.endPairing() }) { PairingSheet(model: model) }
        }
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
                    case .confirmCode:
                        Text("Does \(f.qr.macName) show this code?").font(.headline)
                        Text(f.code).font(.system(size: 48, design: .monospaced).bold())
                        Button("Yes, it matches") { model.confirmPairing() }.buttonStyle(.borderedProminent)
                    case .waitingForMac:
                        ProgressView(); Text("Confirm on your Mac, then enter its password there.")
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
