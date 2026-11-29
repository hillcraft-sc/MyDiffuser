@preconcurrency import CoreBluetooth
import Foundation
import Observation

/// Talks to the diffuser over Bluetooth (service FFF0: write FFF2, notifications FFF1).
/// Everything runs on the main actor; CoreBluetooth is given the main queue, so its callbacks arrive there.
@MainActor
@Observable
final class DiffuserController: NSObject {
    enum Connection: Equatable {
        case bluetoothUnavailable(String)
        case idle
        case scanning
        case connecting(String)
        case connected(String)
    }

    struct Found: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    private(set) var connection: Connection = .idle
    private(set) var found: [Found] = []
    private(set) var status = DiffuserStatus()
    private(set) var signal: Int?
    private(set) var notice: String?

    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var known: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var active: CBPeripheral?
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var assembler = AromaFrameAssembler()
    @ObservationIgnored private var outbox: [AromaFrame] = []
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var userDisconnected = false
    @ObservationIgnored private var holdOff: [UInt8: Date] = [:]     // ignore stale read replies right after a command

    nonisolated(unsafe) private static let service = CBUUID(string: "FFF0")
    nonisolated(unsafe) private static let writeUUID = CBUUID(string: "FFF2")
    nonisolated(unsafe) private static let notifyUUID = CBUUID(string: "FFF1")
    nonisolated private static let lastDeviceKey = "lastDiffuserID"
    nonisolated private static let namePrefix = "diffuser."

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: Actions

    func startScan() {
        guard central.state == .poweredOn else { return }
        found = []
        if case .connected = connection {} else { connection = .scanning }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func connect(to id: UUID) {
        guard let peripheral = known[id] else { return }
        central.stopScan()
        userDisconnected = false
        connection = .connecting(peripheral.name ?? "Diffuser")
        active = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    func disconnect() {
        userDisconnected = true
        UserDefaults.standard.removeObject(forKey: Self.lastDeviceKey)
        if let active { central.cancelPeripheralConnection(active) }
        reset(to: .idle)
        startScan()
    }

    func setDiffuser(_ on: Bool) {
        holdOff[AromaFrame.Parameter.diffuser.rawValue] = Date().addingTimeInterval(1.5)
        status.diffuserOn = on
        send(.setDiffuser(on))
        confirmLater(.diffuser)
    }

    func setFan(_ on: Bool) {
        holdOff[AromaFrame.Parameter.fan.rawValue] = Date().addingTimeInterval(1.5)
        status.fanOn = on
        send(.setFan(on))
        confirmLater(.fan)
    }

    func refresh() {
        send(.read(.fan))
        send(.read(.diffuser))
        active?.readRSSI()
    }

    // MARK: Sending

    private func send(_ frame: AromaFrame) {
        outbox.append(frame)
        pump()
    }

    private func pump() {
        guard !writing, let peripheral = active, let characteristic = writeCharacteristic, !outbox.isEmpty else { return }
        writing = true
        peripheral.writeValue(outbox.removeFirst().encoded(), for: characteristic, type: .withResponse)
    }

    /// Ask the diffuser what it now believes, so the switch shows the truth even if the command was refused.
    private func confirmLater(_ parameter: AromaFrame.Parameter) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            self.send(.read(parameter))
        }
    }

    private func reset(to connection: Connection) {
        refreshTask?.cancel(); refreshTask = nil
        active = nil; writeCharacteristic = nil
        outbox = []; writing = false; assembler = AromaFrameAssembler()
        status = DiffuserStatus(); signal = nil
        self.connection = connection
    }

    private func startRefreshing() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            while !Task.isCancelled {
                self.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func reconnectToLastDevice() {
        guard central.state == .poweredOn, active == nil,
              let text = UserDefaults.standard.string(forKey: Self.lastDeviceKey), let id = UUID(uuidString: text),
              let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        known[id] = peripheral
        connect(to: id)
    }
}

// MARK: - CoreBluetooth callbacks (delivered on the main queue)

extension DiffuserController: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            switch state {
            case .poweredOn:
                if case .bluetoothUnavailable = connection { connection = .idle }
                reconnectToLastDevice()
                if active == nil { startScan() }
            case .unauthorized:
                connection = .bluetoothUnavailable("Bluetooth access is off for this app. Turn it on in Settings.")
            case .poweredOff:
                connection = .bluetoothUnavailable("Bluetooth is turned off.")
            case .unsupported:
                connection = .bluetoothUnavailable("This device has no Bluetooth.")
            default:
                break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard name.hasPrefix(Self.namePrefix) else { return }
        let id = peripheral.identifier, strength = RSSI.intValue
        MainActor.assumeIsolated {
            known[id] = peripheral
            if let index = found.firstIndex(where: { $0.id == id }) { found[index].rssi = strength }
            else { found.append(Found(id: id, name: name, rssi: strength)) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { peripheral.discoverServices([Self.service]) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            notice = "Could not connect. Move closer to the diffuser and try again."
            reset(to: .idle); startScan()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            let wasUser = userDisconnected
            reset(to: .idle)
            if !wasUser {
                notice = "Connection lost. Reconnecting…"
                active = peripheral; peripheral.delegate = self
                connection = .connecting(peripheral.name ?? "Diffuser")
                central.connect(peripheral)            // stays pending until the diffuser is back in range
            }
        }
    }
}

extension DiffuserController: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
                notice = "This does not look like a supported diffuser."; return
            }
            peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                if characteristic.uuid == Self.writeUUID { writeCharacteristic = characteristic }
                if characteristic.uuid == Self.notifyUUID { peripheral.setNotifyValue(true, for: characteristic) }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.notifyUUID, error == nil, characteristic.isNotifying else {
                if error != nil { notice = "Could not subscribe to the diffuser's replies." }
                return
            }
            notice = nil
            connection = .connected(peripheral.name ?? "Diffuser")
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastDeviceKey)
            startRefreshing()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if error != nil { notice = "A command was not accepted by the diffuser." }
            Task { @MainActor in                       // small gap between writes: the diffuser answers one at a time
                try? await Task.sleep(for: .milliseconds(250))
                self.writing = false
                self.pump()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.notifyUUID, let value = characteristic.value else { return }
        MainActor.assumeIsolated {
            for frame in assembler.feed(value) {
                // The diffuser answers a write with its new state ("status" frames), which is always trusted. A plain read reply that
                // arrives just after a command may have been requested before it, so it is ignored for a moment.
                if frame.command == AromaFrame.Command.read.rawValue, let until = holdOff[frame.parameter], Date() < until { continue }
                status.apply(frame)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let strength = RSSI.intValue
        MainActor.assumeIsolated { signal = strength }
    }
}
