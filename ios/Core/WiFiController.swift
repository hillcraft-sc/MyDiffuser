import Foundation
import Observation

/// Controls the diffuser through your MQTT broker, using the topics the Home Assistant bridge publishes.
@MainActor
@Observable
final class WiFiController {
    enum Connection: Equatable {
        case notConfigured
        case connecting
        case connected
        case failed(String)
    }

    struct DeviceState: Equatable {
        var online: Bool?
        var diffuserOn: Bool?
        var fanOn: Bool?
    }

    private(set) var connection: Connection = .notConfigured
    private(set) var devices: [String: DeviceState] = [:]
    private(set) var tick = 0                                    // bumped when a temporary override expires, to refresh the screen
    var selectedMAC: String? { didSet { UserDefaults.standard.set(selectedMAC, forKey: Keys.mac) } }

    @ObservationIgnored private var client: MQTTClient?
    @ObservationIgnored private var overrides: [String: (value: Bool, until: Date)] = [:]

    private enum Keys {
        static let host = "broker.host", port = "broker.port", user = "broker.user", mac = "broker.mac", password = "broker.password"
    }

    init() {
        selectedMAC = UserDefaults.standard.string(forKey: Keys.mac)
    }

    // MARK: Settings

    var host: String { UserDefaults.standard.string(forKey: Keys.host) ?? "" }
    var port: String { UserDefaults.standard.string(forKey: Keys.port) ?? "1883" }
    var username: String { UserDefaults.standard.string(forKey: Keys.user) ?? "" }
    var hasPassword: Bool { KeychainStore.read(Keys.password) != nil }
    var isConfigured: Bool { !host.isEmpty && !username.isEmpty && hasPassword }

    /// Saves the broker settings (the password goes to the Keychain; an empty password keeps the one already saved) and reconnects.
    func save(host: String, port: String, username: String, password: String) {
        let d = UserDefaults.standard
        d.set(host.trimmingCharacters(in: .whitespaces), forKey: Keys.host)
        d.set(port.trimmingCharacters(in: .whitespaces), forKey: Keys.port)
        d.set(username.trimmingCharacters(in: .whitespaces), forKey: Keys.user)
        if !password.isEmpty { KeychainStore.write(password, account: Keys.password) }
        restart()
    }

    func forgetSettings() {
        client?.disconnect(); client = nil
        let d = UserDefaults.standard
        [Keys.host, Keys.port, Keys.user, Keys.mac].forEach { d.removeObject(forKey: $0) }
        KeychainStore.delete(Keys.password)
        devices = [:]; selectedMAC = nil; connection = .notConfigured
    }

    // MARK: Connecting

    func start() {
        guard client == nil else { return }
        guard isConfigured, let port = UInt16(port), let password = KeychainStore.read(Keys.password) else { connection = .notConfigured; return }
        let client = MQTTClient(.init(host: host, port: port, username: username, password: password,
                                      clientID: "aroma-app-" + String(UUID().uuidString.prefix(8))))
        client.onState = { [weak self] state in self?.clientStateChanged(state) }
        client.onMessage = { [weak self] topic, payload in self?.received(topic, payload) }
        client.subscribe(AromaTopics.subscriptions)
        self.client = client
        connection = .connecting
        client.connect()
    }

    func restart() {
        client?.disconnect(); client = nil
        devices = [:]
        start()
    }

    private func clientStateChanged(_ state: MQTTClient.State) {
        switch state {
        case .connected: connection = .connected
        case .connecting: connection = .connecting
        case .failed(let message): connection = .failed(message); markOffline()
        case .disconnected: connection = isConfigured ? .connecting : .notConfigured
        }
    }

    private func markOffline() {
        for mac in devices.keys { devices[mac]?.online = nil }
    }

    // MARK: Messages in

    private func received(_ topic: String, _ payload: Data) {
        guard let message = AromaTopics.parse(topic: topic, payload: payload) else { return }
        switch message {
        case .availability(let mac, let online): devices[mac, default: DeviceState()].online = online
        case .diffuser(let mac, let on): devices[mac, default: DeviceState()].diffuserOn = on; settle("diffuser", mac: mac, value: on)
        case .fan(let mac, let on): devices[mac, default: DeviceState()].fanOn = on; settle("fan", mac: mac, value: on)
        }
        if selectedMAC == nil, devices.count == 1 { selectedMAC = devices.keys.first }
    }

    /// A state message that matches what we just asked for ends the temporary "as tapped" display early.
    private func settle(_ name: String, mac: String, value: Bool) {
        if mac == selectedMAC, let pending = overrides[name], pending.value == value { overrides[name] = nil }
    }

    // MARK: What the screen shows

    var deviceList: [String] { devices.keys.sorted() }
    private var current: DeviceState? { selectedMAC.flatMap { devices[$0] } }
    var isOnline: Bool { connection == .connected && current?.online == true }
    var hasDevice: Bool { current != nil }

    var status: DiffuserStatus {
        _ = tick
        var status = DiffuserStatus()
        status.diffuserOn = shown("diffuser", received: current?.diffuserOn)
        status.fanOn = shown("fan", received: current?.fanOn)
        return status
    }

    /// While a tap is waiting to be confirmed, show the value that was tapped (for up to 5 s) so the switch never jumps back.
    private func shown(_ name: String, received: Bool?) -> Bool? {
        if let pending = overrides[name], pending.until > Date() { return pending.value }
        return received
    }

    // MARK: Commands out

    func setDiffuser(_ on: Bool) { send("diffuser", on) }
    func setFan(_ on: Bool) { send("fan", on) }

    private func send(_ name: String, _ on: Bool) {
        guard let mac = selectedMAC else { return }
        overrides[name] = (on, Date().addingTimeInterval(5))
        client?.publish(AromaTopics.command(mac: mac, switchName: name), on ? "ON" : "OFF")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5.2))
            self.tick += 1
        }
    }
}
