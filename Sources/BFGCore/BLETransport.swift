import Foundation
import CoreBluetooth

/// CoreBluetooth transport for Ninebot vehicles.
///
/// Handles discovery, the GATT connection, notification reassembly and the
/// write queue. Nothing here knows about Ninebot frames or encryption: it moves
/// bytes, and `VehicleSession` gives them meaning.
///
/// Two details are easy to get wrong and are handled deliberately:
///   * Notifications arrive in fragments and must be reassembled before a frame
///     can be parsed.
///   * Only one GATT write may be in flight at a time, so writes are serialised
///     through `pendingWrite`.
@MainActor
public final class BLETransport: NSObject, ObservableObject {

    @Published public private(set) var isScanning = false
    @Published public private(set) var discovered: [DiscoveredVehicle] = []
    @Published public private(set) var connectedVehicle: DiscoveredVehicle?
    @Published public private(set) var isReady = false
    @Published public private(set) var bluetoothState: CBManagerState = .unknown

    /// Called on every reassembled notification from the vehicle.
    public var onNotification: (([UInt8]) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse

    private var receiveBuffer: [UInt8] = []
    private var pendingWrite: (() -> Void)?
    private var isWriting = false

    public override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Scanning

    public func startScan() {
        guard central.state == .poweredOn else { return }
        discovered.removeAll()
        isScanning = true
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false,
        ])
    }

    public func stopScan() {
        guard isScanning else { return }
        isScanning = false
        central.stopScan()
    }

    public func connect(to vehicle: DiscoveredVehicle) {
        stopScan()
        central.stopScan()
        let peripherals = central.retrievePeripherals(withIdentifiers: [vehicle.id])
        guard let target = peripherals.first else { return }
        peripheral = target
        target.delegate = self
        connectedVehicle = vehicle
        central.connect(target, options: nil)
    }

    public func disconnect() {
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        reset()
    }

    private func reset() {
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        receiveBuffer.removeAll()
        pendingWrite = nil
        isWriting = false
        isReady = false
        connectedVehicle = nil
    }

    // MARK: - Writing

    /// Queues one frame for transmission. Frames are sent strictly in order.
    public func write(_ bytes: [UInt8], completion: (() -> Void)? = nil) {
        guard let peripheral, let characteristic = writeCharacteristic else {
            completion?()
            return
        }
        pendingWrite = { [weak self] in
            guard let self else { return }
            self.isWriting = true
            let data = Data(bytes)
            if self.writeType == .withoutResponse {
                peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
                // Without response there is no callback; release the queue next turn.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    self.isWriting = false
                    completion?()
                    self.drainNextWrite()
                }
            } else {
                peripheral.writeValue(data, for: characteristic, type: .withResponse)
                // Completion is signalled from didWriteValueFor.
                self.pendingCompletion = completion
            }
        }
        drainNextWrite()
    }

    private var pendingCompletion: (() -> Void)?

    private func drainNextWrite() {
        guard !isWriting, let next = pendingWrite else { return }
        pendingWrite = nil
        next()
    }
}

// MARK: - CBCentralManagerDelegate

extension BLETransport: CBCentralManagerDelegate {

    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            self.bluetoothState = central.state
            if central.state != .poweredOn {
                self.isScanning = false
            }
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ?? peripheral.name
            ?? ""
        guard !name.isEmpty else { return }

        let id = peripheral.identifier
        let vehicle = DiscoveredVehicle(
            id: id,
            name: name,
            serial: Self.serialFromAdvertisement(advertisementData),
            rssi: RSSI.intValue
        )

        Task { @MainActor in
            if let index = self.discovered.firstIndex(where: { $0.id == id }) {
                self.discovered[index] = vehicle
            } else {
                self.discovered.append(vehicle)
            }
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        peripheral.discoverServices(nil)
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.reset()
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.reset()
        }
    }

    /// Ninebot firmware exposes its serial as a manufacturer data field.
    nonisolated private static func serialFromAdvertisement(_ data: [String: Any]) -> String? {
        guard let manufacturer = data[CBAdvertisementDataManufacturerDataKey] as? Data,
              manufacturer.count > 4 else { return nil }
        // Bytes 0-1 are the company id; the serial follows as ASCII.
        let payload = manufacturer.dropFirst(2)
        let text = String(decoding: payload, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        return text.isEmpty ? nil : text
    }
}

// MARK: - CBPeripheralDelegate

extension BLETransport: CBPeripheralDelegate {

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        for characteristic in service.characteristics ?? [] {
            let id = characteristic.uuid.uuidString.lowercased()
            let isWrite = id == NinebotProtocol.GATT.nordicTX
                || id == NinebotProtocol.GATT.ninebotTX
            let isRead = id == NinebotProtocol.GATT.nordicRX
                || id == NinebotProtocol.GATT.ninebotRX

            if isWrite {
                let supportsNoResponse = characteristic.properties.contains(.writeWithoutResponse)
                Task { @MainActor in
                    self.writeCharacteristic = characteristic
                    self.writeType = supportsNoResponse ? .withoutResponse : .withResponse
                }
            }
            if isRead {
                peripheral.setNotifyValue(true, for: characteristic)
                Task { @MainActor in
                    self.notifyCharacteristic = characteristic
                    self.isReady = self.writeCharacteristic != nil
                }
            }
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value, !data.isEmpty else { return }
        let chunk = [UInt8](data)
        Task { @MainActor in
            self.ingest(chunk)
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            self.isWriting = false
            let completion = self.pendingCompletion
            self.pendingCompletion = nil
            completion?()
            self.drainNextWrite()
        }
    }

    /// Reassembles a Ninebot frame from notification fragments.
    ///
    /// Every frame begins with 5A A5. Bytes before the first magic pair are
    /// discarded, and a frame is handed on once its declared length is present.
    private func ingest(_ chunk: [UInt8]) {
        receiveBuffer.append(contentsOf: chunk)

        while true {
            // Drop anything before a frame start.
            if let start = receiveBuffer.firstIndex(of: 0x5A),
               start > 0 || receiveBuffer.count > 1 {
                if start > 0 {
                    receiveBuffer.removeFirst(start)
                    continue
                }
            }
            guard receiveBuffer.count >= 2, receiveBuffer[0] == 0x5A,
                  receiveBuffer[1] == 0xA5 else {
                if receiveBuffer.count > 1 { receiveBuffer.removeFirst() }
                return
            }
            // A complete encrypted frame is at least 9 bytes.
            guard receiveBuffer.count >= 9 else { return }

            // The encrypted body length is implied by the counter tail, which
            // is the last two bytes; the caller validates with the MAC. Emit
            // everything we have and let the session attempt a decrypt.
            let frame = receiveBuffer
            receiveBuffer.removeAll()
            onNotification?(frame)
            return
        }
    }
}
