import CoreBluetooth

/// Finds the HT500 over Bluetooth LE, connects, and keeps reconnecting until `close()`. Everything runs on the main queue.
final class AdapterLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onReady: () -> Void = {}
    var onBytes: ([UInt8]) -> Void = { _ in }
    var onLost: () -> Void = {}
    var log: (String) -> Void = { _ in }

    private static let service = CBUUID(string: "FFF0")
    private static let notify = CBUUID(string: "FFF1")
    private static let write = CBUUID(string: "FFF2")
    private static let savedKey = "adapter"

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writer: CBCharacteristic?
    private var isOpen = false

    func open() {
        isOpen = true
        if let central { centralManagerDidUpdateState(central) } else { central = CBCentralManager(delegate: self, queue: .main) }
    }

    func close() {
        isOpen = false
        writer = nil
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
    }

    func send(_ bytes: [UInt8]) {
        guard let peripheral, let writer else { return }
        peripheral.writeValue(Data(bytes), for: writer, type: .withResponse)
    }

    private func connect(_ found: CBPeripheral) {
        peripheral = found
        found.delegate = self
        // Never times out: it completes whenever the adapter comes into range, also in the background.
        central?.connect(found)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard isOpen else { return }
        guard central.state == .poweredOn else {
            log(central.state == .unauthorized ? "Bluetooth isn't allowed for this app (Settings > Privacy)" : "Waiting for Bluetooth")
            peripheral = nil
            if writer != nil { writer = nil; onLost() }
            return
        }
        guard peripheral == nil else { return }
        // Scanning without a service filter doesn't work in the background, so after the first time go straight to it.
        if let id = UserDefaults.standard.string(forKey: Self.savedKey).flatMap(UUID.init),
           let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            log("Connecting to the adapter")
            connect(known)
        } else {
            log("Looking for the adapter")
            central.scanForPeripherals(withServices: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover found: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? found.name ?? ""
        guard peripheral == nil, name.hasPrefix("CodeReader") else { return }
        central.stopScan()
        log("Found \(name)")
        connect(found)
    }

    func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        connected.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect failed: CBPeripheral, error: Error?) {
        lost(failed, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral gone: CBPeripheral, error: Error?) {
        lost(gone, error)
    }

    private func lost(_ gone: CBPeripheral, _ error: Error?) {
        guard gone == peripheral else { return }
        writer = nil
        log("Adapter disconnected" + (error.map { ": \($0.localizedDescription)" } ?? ""))
        onLost()
        if isOpen { connect(gone) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = p.services?.first(where: { $0.uuid == Self.service }) else { return log("The adapter has no FFF0 service") }
        p.discoverCharacteristics([Self.notify, Self.write], for: service)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let notify = service.characteristics?.first(where: { $0.uuid == Self.notify }),
              let write = service.characteristics?.first(where: { $0.uuid == Self.write }) else { return log("The adapter's data channel is missing") }
        writer = write
        p.setNotifyValue(true, for: notify)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error { return log("Couldn't subscribe to the adapter: \(error.localizedDescription)") }
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedKey)
        log("Adapter connected")
        onReady()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let data = characteristic.value { onBytes([UInt8](data)) }
    }
}
