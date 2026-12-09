import CoreBluetooth
import UnlockKit
import os

/// Scans for the MacUnlock service, stays connected, and relays frames. The link is untrusted;
/// signatures are checked by the model.
@MainActor final class BLECentral: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    var onMessage: (Data) -> Void = { _ in }
    var onChange: () -> Void = {}
    var onRSSI: (Int) -> Void = { _ in }
    private var rssiLoops: Set<UUID> = []
    private(set) var stateText = "Starting"

    private let log = Logger(subsystem: "com.macunlock", category: "ble")
    private var manager: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var responseChars: [UUID: CBCharacteristic] = [:]
    private var reassemblers: [UUID: Reassembler] = [:]
    private var nextMessageID: UInt16 = 0
    private let serviceID = CBUUID(string: BLE.serviceUUID)

    var connectedCount: Int { responseChars.count }

    func start() {
        manager = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "com.macunlock.central"])
    }

    func send(_ message: Data) -> Bool {
        guard !responseChars.isEmpty else { return false }
        nextMessageID &+= 1
        for (id, char) in responseChars {
            guard let p = peripherals[id],
                  let frames = try? Chunker.split(message, messageID: nextMessageID, mtu: p.maximumWriteValueLength(for: .withResponse))
            else { continue }
            for f in frames { p.writeValue(f, for: char, type: .withResponse) }
        }
        return true
    }

    private func scan() {
        manager.scanForPeripherals(withServices: [serviceID])
        stateText = connectedCount > 0 ? "Connected" : "Looking for your Mac"
        onChange()
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: scan()
        case .unauthorized: stateText = "Bluetooth permission denied"; onChange()
        case .poweredOff: stateText = "Bluetooth is off"; onChange()
        default: stateText = "Bluetooth unavailable"; onChange()
        }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        for p in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] { adopt(p) }
    }

    private func adopt(_ p: CBPeripheral) {
        peripherals[p.identifier] = p
        p.delegate = self
        if p.state == .connected { p.discoverServices([serviceID]) } else { manager.connect(p) }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        if peripherals[p.identifier] == nil { adopt(p) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([serviceID]) }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { manager.connect(p) }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        responseChars[p.identifier] = nil; reassemblers[p.identifier] = nil; rssiLoops.remove(p.identifier)
        stateText = "Looking for your Mac"; onChange()
        manager.connect(p)   // pending connect: iOS completes it when the Mac is back in range
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == serviceID {
            p.discoverCharacteristics([CBUUID(string: BLE.requestUUID), CBUUID(string: BLE.responseUUID)], for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] {
            if c.uuid == CBUUID(string: BLE.requestUUID) { p.setNotifyValue(true, for: c) }
            if c.uuid == CBUUID(string: BLE.responseUUID) { responseChars[p.identifier] = c }
        }
        if responseChars[p.identifier] != nil {
            stateText = "Connected"; onChange()
            if rssiLoops.insert(p.identifier).inserted { p.readRSSI() }
        }
    }

    /// Signal strength is read every ~3 s while connected and the app is running (iOS suspends timers in the background).
    func peripheral(_ p: CBPeripheral, didReadRSSI rssi: NSNumber, error: Error?) {
        if error == nil, rssi.intValue < 0 { onRSSI(rssi.intValue) }   // 127 means "unavailable"
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak p] in
            if let p, p.state == .connected { p.readRSSI() }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let value = c.value else { return }
        var re = reassemblers[p.identifier] ?? Reassembler()
        do {
            if let full = try re.add(value) { onMessage(full) }
            reassemblers[p.identifier] = re
        } catch { reassemblers[p.identifier] = nil }
    }
}
