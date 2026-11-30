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

    typealias SaveResult = ScheduleSaveResult
    private(set) var saveResult: SaveResult?

    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var known: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var active: CBPeripheral?
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var assembler = AromaFrameAssembler()
    @ObservationIgnored private var outbox: [AromaFrame] = []
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var awaiting: (command: UInt8, parameter: UInt8)?      // the reply we are waiting for before sending more
    @ObservationIgnored private var awaitingToken = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var userDisconnected = false
    @ObservationIgnored private var enabled = false              // Bluetooth is only used when the app asks for it
    @ObservationIgnored private var pendingSave: (mask: UInt8, day: DaySchedule, verifying: Bool, attempts: Int)?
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

    /// Start using Bluetooth: reconnect to the remembered diffuser, or look for one.
    func activate() {
        enabled = true
        userDisconnected = false
        guard central.state == .poweredOn else { return }
        reconnectToLastDevice()
        if active == nil { startScan() }
    }

    /// Stop using Bluetooth (disconnect, but remember the diffuser) so the diffuser's single Bluetooth connection is free.
    func deactivate() {
        enabled = false
        central.stopScan()
        if let active { userDisconnected = true; central.cancelPeripheralConnection(active) }
        found = []
        reset(to: .idle)
    }

    func startScan() {
        guard enabled, central.state == .poweredOn else { return }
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

    func requestSchedule() {
        send(.read(.schedule))
    }

    /// Writes `day` to every day in `dayMask`, then reads the schedule back to confirm the diffuser stored it.
    func saveSchedule(_ day: DaySchedule, dayMask: UInt8) {
        guard case .connected = connection else { saveResult = .failed("Not connected to the diffuser."); return }
        saveResult = .saving
        pendingSave = (dayMask, day, false, 0)
        send(.writeSchedule(dayMask: dayMask, day: day))
        verifySaveLater()
    }

    func clearSaveResult() { saveResult = nil }

    private func verifySaveLater() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard self.pendingSave != nil else { return }
            self.pendingSave?.verifying = true
            self.send(.read(.schedule))
        }
    }

    /// Called when a schedule read arrives while a save is being verified.
    private func checkSave(against week: WeekSchedule) {
        guard let pending = pendingSave, pending.verifying else { return }
        let stored = (0..<WeekSchedule.dayCount).allSatisfy { index in
            pending.mask & WeekSchedule.mask(forDay: index) == 0 || week.days[index] == pending.day
        }
        if stored {
            saveResult = .saved; pendingSave = nil
        } else if pending.attempts < 1 {            // one more look, in case this reply was requested before the write landed
            pendingSave?.attempts += 1; pendingSave?.verifying = false
            verifySaveLater()
        } else {
            saveResult = .failed("The diffuser reports different values than were sent. Check the schedule and try again.")
            pendingSave = nil
        }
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

    /// One request at a time: the next one is sent only after the diffuser has answered the last (or a timeout passes).
    /// Sending while it is still streaming a long reply (the schedule is ~19 messages) can make a weak link drop.
    private func pump() {
        guard !writing, awaiting == nil, let peripheral = active, let characteristic = writeCharacteristic, !outbox.isEmpty else { return }
        writing = true
        let frame = outbox.removeFirst()
        awaiting = (frame.command, frame.parameter)
        awaitingToken += 1
        let token = awaitingToken
        let timeout: Double = frame.parameter == AromaFrame.Parameter.schedule.rawValue ? 5 : 2
        peripheral.writeValue(frame.encoded(), for: characteristic, type: .withResponse)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(timeout))
            if self.awaitingToken == token, self.awaiting != nil { self.awaiting = nil; self.pump() }
        }
    }

    private func replyArrived(_ frame: AromaFrame) {
        guard let waiting = awaiting, frame.command == waiting.command, frame.parameter == waiting.parameter else { return }
        awaiting = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            self.pump()
        }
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
        outbox = []; writing = false; awaiting = nil; assembler = AromaFrameAssembler()
        status = DiffuserStatus(); signal = nil; pendingSave = nil
        DebugLog.log("bluetooth reset -> \(connection)")
        self.connection = connection
    }

    /// Once per connection: the model, firmware, serial and Wi-Fi address. They join the same one-at-a-time queue as everything else.
    private func readDeviceInfo() {
        send(.read(.deviceInfo))
        send(.read(.wifiAddress))
    }

    private func startRefreshing() {
        readDeviceInfo()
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
                if enabled { reconnectToLastDevice(); if active == nil { startScan() } }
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
                notice = "Connection lost (\(error?.localizedDescription ?? "no reason given")). Reconnecting…"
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
                let infoBefore = status.info
                status.apply(frame)
                if let info = status.info, info != infoBefore { DeviceInfoCache.save(info) }
                replyArrived(frame)
                if frame.parameter == 0x16, frame.data == Array("NACK".utf8), pendingSave != nil {
                    saveResult = .failed("The diffuser refused the schedule."); pendingSave = nil
                }
                if frame.parameter == AromaFrame.Parameter.schedule.rawValue, let week = status.schedule { checkSave(against: week) }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let strength = RSSI.intValue
        MainActor.assumeIsolated { signal = strength }
    }
}

// MARK: - Schedule source (Bluetooth)

extension DiffuserController: ScheduleSource {
    var weekSchedule: WeekSchedule? { status.schedule }
    var scheduleSaveResult: ScheduleSaveResult? { saveResult }
    var waitingHint: String { "Reading the schedule from the diffuser…" }
}
