import Observation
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
    private var seen: Set<UUID> = []
    private var withServices: Set<UUID> = []
    private var lastSighting: [UUID: Date] = [:]
    /// Peripherals that have shown our service. Remembered across launches: a standing connect to one of these is how
    /// the phone gets the Mac back (out of range, Bluetooth off, relaunch), since connecting to its advertisement never completes.
    private var knownMacs = Set((UserDefaults.standard.stringArray(forKey: "knownMacs") ?? []).compactMap(UUID.init)) {
        didSet { UserDefaults.standard.set(knownMacs.map(\.uuidString), forKey: "knownMacs") }
    }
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
        // Restoration lets iOS relaunch the app in the background when a standing connect completes or the Mac sends something.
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
        // shortcut: unfiltered scan to debug discovery; restore withServices: [serviceID] (required for background scanning) once pairing works
        // Duplicates on, so a scan response carrying the service UUID that arrives after the first packet still reaches us.
        manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        stateText = connectedCount > 0 ? "Connected" : "Looking for your Mac"
        onChange()
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:
            // Probe: links the system already holds (e.g. Continuity to this Mac). Ours first, then any LE device.
            let ours = c.retrieveConnectedPeripherals(withServices: [serviceID])
            let any = c.retrieveConnectedPeripherals(withServices: [CBUUID(string: "1800"), CBUUID(string: "180A")])
            // The Mac's service is reachable over the link iOS already keeps to it (Continuity); a fresh connect to its
            // advertised address never completes. Try system-connected devices first, keep the one that has our service.
            let candidates = ours.isEmpty ? any : ours
            let remembered = c.retrievePeripherals(withIdentifiers: Array(knownMacs))
            remembered.forEach(adopt)
            if candidates.isEmpty && remembered.isEmpty { scan() } else { candidates.forEach(adopt) }
        case .unauthorized: stateText = "Bluetooth permission denied"; onChange()
        case .poweredOff: stateText = "Bluetooth is off"; onChange()
        default: stateText = "Bluetooth unavailable"; onChange()
        }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        // Called before poweredOn, when connect() isn't allowed yet: hold them; poweredOn re-adopts known Macs.
        for p in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] { peripherals[p.identifier] = p; p.delegate = self }
    }

    private func adopt(_ p: CBPeripheral) {
        peripherals[p.identifier] = p
        p.delegate = self
        // connect() even when the system already holds the link: it registers our claim (needed for restoration) and
        // didConnect fires at once. For a known Mac it is a standing request with no timeout.
        if p.state == .connected || knownMacs.contains(p.identifier) {
            manager.connect(p)
            if p.state != .connected { stateText = "Waiting for your Mac to come in range"; onChange() }
        } else { connect(p, attempt: 1) }
    }

    /// A connect that never completes gets cancelled and retried; the status shows the attempt count for debugging.
    private func connect(_ p: CBPeripheral, attempt: Int) {
        manager.stopScan()   // LightBlue connects fine; we were connecting while still scanning with duplicates on
        manager.connect(p)
        stateText = "Found a Mac, connecting (try \(attempt))"; onChange()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak p] in
            guard let self, let p, p.state != .connected, self.responseChars[p.identifier] == nil else { return }
            // Forget it: a Mac's private address rotates, so the next advertisement gives a fresh peripheral to connect to.
            self.manager.cancelPeripheralConnection(p)
            self.peripherals[p.identifier] = nil
            self.scan()
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let ids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let isNew = seen.insert(p.identifier).inserted
        if !ids.isEmpty, withServices.insert(p.identifier).inserted {   // log each device once it shows any service UUID
            let n = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? "-"
        }
        guard ids.contains(serviceID) else {
            if isNew, connectedCount == 0, peripherals.isEmpty { stateText = "Looking for your Mac (\(seen.count) other devices seen)"; onChange() }
            return
        }
        // Only connect on a live advertisement: the second sighting within 1.5 s, not a cached first report.
        let now = Date(), last = lastSighting[p.identifier]
        lastSighting[p.identifier] = now
        guard let last, now.timeIntervalSince(last) < 1.5 else { return }
        if peripherals[p.identifier] == nil { adopt(p) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        stateText = "Connected, looking for service"; onChange(); p.discoverServices([serviceID])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if knownMacs.contains(p.identifier) { manager.connect(p); return }
        stateText = "Connect failed: \(error?.localizedDescription ?? "unknown")"; onChange()
        peripherals[p.identifier] = nil; scan()
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        responseChars[p.identifier] = nil; reassemblers[p.identifier] = nil; rssiLoops.remove(p.identifier)
        if knownMacs.contains(p.identifier) {
            stateText = "Waiting for your Mac to come in range"; onChange()
            manager.connect(p)   // standing request: completes when the Mac is back, even in the background
            return
        }
        stateText = "Looking for your Mac"; onChange()
        peripherals[p.identifier] = nil; scan()   // rediscover rather than reuse a possibly stale address
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { stateText = "Service discovery failed: \(error.localizedDescription)"; onChange() }
        else if !(p.services ?? []).contains(where: { $0.uuid == serviceID }), knownMacs.contains(p.identifier), p.state == .connected {
            // The agent quit but the system link to the Mac stays up: look again until the agent is back.
            stateText = "Mac app not running"; onChange()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak p, serviceID] in
                if let p, p.state == .connected { p.discoverServices([serviceID]) }
            }
        }
        else if !(p.services ?? []).contains(where: { $0.uuid == serviceID }) {
            manager.cancelPeripheralConnection(p)   // releases only our claim; the system's own link stays
            peripherals[p.identifier] = nil
            if peripherals.isEmpty { scan() }
        }
        for s in p.services ?? [] where s.uuid == serviceID {
            knownMacs.insert(p.identifier)
            p.discoverCharacteristics([CBUUID(string: BLE.requestUUID), CBUUID(string: BLE.responseUUID)], for: s)
        }
    }

    /// Fired when the agent quits or restarts: its service vanishes from the link iOS keeps to the Mac.
    func peripheral(_ p: CBPeripheral, didModifyServices invalidated: [CBService]) {
        responseChars[p.identifier] = nil; reassemblers[p.identifier] = nil
        stateText = "Mac app not running"; onChange()
        p.discoverServices([serviceID])
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        if let error { stateText = "Characteristic discovery failed: \(error.localizedDescription)"; onChange() }
        for c in s.characteristics ?? [] {
            if c.uuid == CBUUID(string: BLE.requestUUID) { p.setNotifyValue(true, for: c) }
            if c.uuid == CBUUID(string: BLE.responseUUID) { responseChars[p.identifier] = c }
        }
        if responseChars[p.identifier] == nil, error == nil { stateText = "Mac characteristics missing (\(s.characteristics?.count ?? 0) found)"; onChange() }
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
