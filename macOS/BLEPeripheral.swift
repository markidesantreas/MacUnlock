import Observation
import CoreBluetooth
import UnlockKit
import os

/// Advertises the MacUnlock service. Phones subscribe to `request` and write to `response`;
/// a Garmin watch uses its own characteristics (`watchRx`/`watchTx`), so the two never see each other's messages.
/// The link is untrusted: everything that arrives is verified upstream.
@MainActor final class BLEPeripheral: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    var onMessage: (Data, UUID) -> Void = { _, _ in }   // message, sending central's connection ID
    var onDisconnect: (UUID) -> Void = { _ in }
    var onSubscribe: (UUID) -> Void = { _ in }   // central connection ID
    var onWatchMessage: (Data) -> Void = { _ in }
    /// Keep advertising while a phone is connected, so a watch can still find this Mac.
    var keepAdvertising = false { didSet { if keepAdvertising { advertise() } } }
    private(set) var stateText = "Starting"
    private(set) var subscriberCount = 0

    private let log = Logger(subsystem: "com.macunlock", category: "ble")
    private var manager: CBPeripheralManager!
    private var requestChar = CBMutableCharacteristic(type: CBUUID(string: BLE.requestUUID), properties: .notify,
                                                      value: nil, permissions: .readable)
    private var watchRx = CBMutableCharacteristic(type: CBUUID(string: BLE.watchRxUUID), properties: .notify,
                                                  value: nil, permissions: .readable)
    private var subscribed: [CBCentral] = []
    private var watchSubscribed: [CBCentral] = []
    private var reassemblers: [UUID: Reassembler] = [:]
    private var outbox: [(frame: Data, to: CBMutableCharacteristic)] = []
    private var nextMessageID: UInt16 = 0
    var onStateChange: () -> Void = {}

    func start() { manager = CBPeripheralManager(delegate: self, queue: .main) }

    /// Broadcast to every subscribed phone; each one checks the deviceID inside the signed message.
    func send(_ message: Data) { send(message, to: subscribed, on: requestChar) }

    /// To every subscribed watch; each one checks the watchID inside the frame.
    func sendWatch(_ message: Data) { send(message, to: watchSubscribed, on: watchRx) }

    private func send(_ message: Data, to centrals: [CBCentral], on char: CBMutableCharacteristic) {
        guard !centrals.isEmpty else { return }
        let mtu = centrals.map(\.maximumUpdateValueLength).min() ?? 20
        nextMessageID &+= 1
        guard let frames = try? Chunker.split(message, messageID: nextMessageID, mtu: mtu) else {
            log.error("message too large to send"); return
        }
        outbox.append(contentsOf: frames.map { ($0, char) })
        flush()
    }

    private func flush() {
        while let next = outbox.first {
            guard manager.updateValue(next.frame, for: next.to, onSubscribedCentrals: nil) else { return }
            outbox.removeFirst()
        }
    }

    /// Also called when pairing starts, so a new phone can find this Mac while another one is connected.
    func advertise() {
        guard let manager, manager.state == .poweredOn, !manager.isAdvertising else { return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: BLE.serviceUUID)]])
    }

    private func setState(_ s: String) { stateText = s; onStateChange() }

    // MARK: CBPeripheralManagerDelegate (queue is .main, so assumeIsolated is safe)

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        do {
            switch p.state {
            case .poweredOn:
                // Fresh objects each power-on: CoreBluetooth asserts if a characteristic is added twice (Bluetooth off/on).
                p.removeAllServices()
                requestChar = CBMutableCharacteristic(type: CBUUID(string: BLE.requestUUID), properties: .notify,
                                                      value: nil, permissions: .readable)
                let responseChar = CBMutableCharacteristic(type: CBUUID(string: BLE.responseUUID), properties: .write,
                                                           value: nil, permissions: .writeable)
                watchRx = CBMutableCharacteristic(type: CBUUID(string: BLE.watchRxUUID), properties: .notify,
                                                  value: nil, permissions: .readable)
                let watchTx = CBMutableCharacteristic(type: CBUUID(string: BLE.watchTxUUID), properties: .write,
                                                      value: nil, permissions: .writeable)
                let service = CBMutableService(type: CBUUID(string: BLE.serviceUUID), primary: true)
                service.characteristics = [requestChar, responseChar, watchRx, watchTx]
                p.add(service)
            case .unauthorized: setState("Bluetooth permission denied")
            case .poweredOff:
                let gone = subscribed.map(\.identifier)
                subscribed.removeAll(); watchSubscribed.removeAll(); subscriberCount = 0; outbox.removeAll(); reassemblers.removeAll()
                setState("Bluetooth is off")
                gone.forEach(onDisconnect)
            default: setState("Bluetooth unavailable")
            }
        }
    }

    func peripheralManager(_ p: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        do {
            if let error { log.error("add service: \(error.localizedDescription, privacy: .public)"); setState("Bluetooth error"); return }
            advertise()
        }
    }

    func peripheralManagerDidStartAdvertising(_ p: CBPeripheralManager, error: Error?) {
        if let error { log.error("advertising: \(error.localizedDescription, privacy: .public)"); setState("Advertising failed: \(error.localizedDescription)") }
        else { setState("Advertising") }
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo c: CBCharacteristic) {
        if c.uuid == watchRx.uuid {
            if !watchSubscribed.contains(where: { $0.identifier == central.identifier }) { watchSubscribed.append(central) }
            return
        }
        do {
            if !subscribed.contains(where: { $0.identifier == central.identifier }) { subscribed.append(central) }
            if !keepAdvertising { p.stopAdvertising() }   // the phone is here; advertising resumes when the last one leaves
            subscriberCount = subscribed.count; onStateChange(); onSubscribe(central.identifier)
        }
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        if c.uuid == watchRx.uuid {
            watchSubscribed.removeAll { $0.identifier == central.identifier }
            reassemblers[central.identifier] = nil
            return
        }
        do {
            subscribed.removeAll { $0.identifier == central.identifier }
            reassemblers[central.identifier] = nil
            subscriberCount = subscribed.count; onStateChange(); onDisconnect(central.identifier)
            if subscribed.isEmpty { advertise() }
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) {
        flush()
    }

    func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        do {
            for r in requests {
                guard let value = r.value else { continue }
                var re = reassemblers[r.central.identifier] ?? Reassembler()
                do {
                    if let full = try re.add(value) {
                        if r.characteristic.uuid == CBUUID(string: BLE.watchTxUUID) { onWatchMessage(full) }
                        else { onMessage(full, r.central.identifier) }
                    }
                    reassemblers[r.central.identifier] = re
                } catch {
                    reassemblers[r.central.identifier] = nil   // drop a broken stream, ignore the rest
                }
            }
            if let first = requests.first { p.respond(to: first, withResult: .success) }
        }
    }
}
