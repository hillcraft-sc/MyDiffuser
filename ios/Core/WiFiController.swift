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
        /// Encryption is on and the broker's certificate is not one the phone trusts: the fingerprint is shown for you to confirm.
        case needsTrust(fingerprint: String)
    }

    struct DeviceState: Equatable {
        var online: Bool?
        var diffuserOn: Bool?
        var fanOn: Bool?
    }

    private(set) var connection: Connection = .notConfigured
    private(set) var devices: [String: DeviceState] = [:]
    private(set) var schedules: [String: [Int: DaySchedule]] = [:]     // per diffuser, per day (0 = Monday)
    private(set) var saveResult: ScheduleSaveResult?
    private(set) var deviceInfos: [String: DeviceInfo] = [:]         // per diffuser, from the bridge's retained info message
    private(set) var liveCycles: [String: LiveCycle] = [:]           // per diffuser; only while the Control screen is asking for them
    private(set) var tick = 0                                    // bumped when a temporary override expires, to refresh the screen
    var selectedMAC: String? { didSet { UserDefaults.standard.set(selectedMAC, forKey: Keys.mac) } }

    @ObservationIgnored private var client: MQTTClient?
    @ObservationIgnored private var connectedSince: Date?
    @ObservationIgnored private var sharedInfo: DeviceInfo?             // the last details this phone stored on the broker, so it does not repeat itself
    @ObservationIgnored private var pendingSave: (mask: UInt8, day: DaySchedule, token: Int)?
    @ObservationIgnored private var saveToken = 0
    @ObservationIgnored private var overrides: [String: (value: Bool, until: Date)] = [:]

    private enum Keys {
        static let host = "broker.host", port = "broker.port", user = "broker.user", mac = "broker.mac", password = "broker.password"
        static let tls = "broker.tls", pin = "broker.pin"
    }

    init() {
        selectedMAC = UserDefaults.standard.string(forKey: Keys.mac)
    }

    // MARK: Settings

    var host: String { UserDefaults.standard.string(forKey: Keys.host) ?? "" }
    var port: String { UserDefaults.standard.string(forKey: Keys.port) ?? "1883" }
    var username: String { UserDefaults.standard.string(forKey: Keys.user) ?? "" }
    var useTLS: Bool { UserDefaults.standard.bool(forKey: Keys.tls) }
    /// The fingerprint of the self-made certificate you chose to trust (a public value, so it is not kept in the Keychain).
    var pinnedFingerprint: String? { UserDefaults.standard.string(forKey: Keys.pin) }
    var hasPassword: Bool { KeychainStore.read(Keys.password) != nil }
    var isConfigured: Bool { !host.isEmpty && !username.isEmpty && hasPassword }

    /// Saves the broker settings (the password goes to the Keychain; an empty password keeps the one already saved) and reconnects.
    func save(host: String, port: String, username: String, password: String, useTLS: Bool = false, pinnedFingerprint: String? = nil) {
        let d = UserDefaults.standard
        let cleanHost = host.trimmingCharacters(in: .whitespaces)
        if cleanHost != self.host { d.removeObject(forKey: Keys.pin) }          // a trusted certificate belongs to one broker address
        if let pin = pinnedFingerprint.flatMap(CertificateFingerprint.normalized) { d.set(pin, forKey: Keys.pin) }
        d.set(useTLS, forKey: Keys.tls)
        d.set(cleanHost, forKey: Keys.host)
        d.set(port.trimmingCharacters(in: .whitespaces), forKey: Keys.port)
        d.set(username.trimmingCharacters(in: .whitespaces), forKey: Keys.user)
        if !password.isEmpty { KeychainStore.write(password, account: Keys.password) }
        restart()
    }

    func forgetSettings() {
        client?.disconnect(); client = nil
        let d = UserDefaults.standard
        [Keys.host, Keys.port, Keys.user, Keys.mac, Keys.tls, Keys.pin].forEach { d.removeObject(forKey: $0) }
        KeychainStore.delete(Keys.password)
        devices = [:]; schedules = [:]; liveCycles = [:]; deviceInfos = [:]; selectedMAC = nil; connection = .notConfigured
    }

    // MARK: Connecting

    func start() {
        guard client == nil else { return }
        guard isConfigured, let port = UInt16(port), let password = KeychainStore.read(Keys.password) else { connection = .notConfigured; return }
        let client = MQTTClient(.init(host: host, port: port, username: username, password: password,
                                      clientID: "aroma-app-" + String(UUID().uuidString.prefix(8)),
                                      security: useTLS ? .tls(pinnedFingerprint: pinnedFingerprint) : .plain))
        client.onState = { [weak self] state in self?.clientStateChanged(state) }
        client.onMessage = { [weak self] topic, payload in self?.received(topic, payload) }
        client.subscribe(AromaTopics.subscriptions)
        self.client = client
        connection = .connecting
        client.connect()
    }

    /// Asks the bridge to report the spray/rest phase once a second for the next half minute. Called repeatedly while the Control screen is open.
    func watchCycle() {
        guard connection == .connected, let mac = selectedMAC else { return }
        client?.publish(AromaTopics.statusWatch(mac: mac), "30")
    }

    /// A phone that has read the diffuser's details over Bluetooth stores them on the broker (retained), so the bridge can put them on Home Assistant's device
    /// page and every other phone sees them without Bluetooth. Does nothing when the broker already holds them.
    func shareDeviceInfo(_ info: DeviceInfo) {
        guard connection == .connected, sharedInfo != info, let address = info.wifiMAC, let topic = AromaTopics.infoTopic(wifiMAC: address),
              let payload = info.sharePayload else { return }
        let mac = topic.split(separator: "/")[1]
        sharedInfo = info
        guard info.needsSharing(brokerHas: deviceInfos[String(mac)]) else { return }
        client?.publish(topic, payload, retain: true)
        DebugLog.log("shared the diffuser's details with the broker")                        // the details themselves are never logged
    }

    /// The same for details this phone merely remembers from an earlier Bluetooth read: they seed the broker only if it holds nothing (see
    /// `DeviceInfo.rememberedDetailsMaySeedBroker`), so a stale copy can never overwrite a newer one.
    func shareRememberedDeviceInfo(_ info: DeviceInfo) {
        guard connection == .connected, sharedInfo != info, let address = info.wifiMAC, let topic = AromaTopics.infoTopic(wifiMAC: address),
              let payload = info.sharePayload, info.needsSharing(brokerHas: nil) else { return }
        let mac = String(topic.split(separator: "/")[1])
        let waited = connectedSince.map { Date().timeIntervalSince($0) } ?? 0
        guard DeviceInfo.rememberedDetailsMaySeedBroker(brokerHas: deviceInfos[mac], secondsConnected: waited) else { return }
        sharedInfo = info
        client?.publish(topic, payload, retain: true)
        DebugLog.log("shared the remembered diffuser details with the broker")
    }

    /// What the selected diffuser told the bridge about itself (model, firmware, serial, Wi-Fi address).
    var deviceInfo: DeviceInfo? { selectedMAC.flatMap { deviceInfos[$0] } }

    /// The live phase of the selected diffuser, or nil when there is no fresh reading.
    func liveCycle(at now: Date = Date()) -> LiveCycle? {
        guard let mac = selectedMAC, let cycle = liveCycles[mac], cycle.isFresh(at: now) else { return nil }
        return cycle
    }

    /// Applies settings from a link once the person has confirmed them. A password is required every time: an empty one is refused, so a link can
    /// never point the password already saved here at a different broker.
    func apply(_ link: SetupLink, password: String) {
        guard !password.isEmpty else { return }
        save(host: link.host, port: String(link.port), username: link.username, password: password, useTLS: link.useTLS, pinnedFingerprint: link.pinnedFingerprint)
    }

    /// The current settings as a link to share. nil when nothing is set up (or the address could not be read back from a link).
    func setupLink(includePassword: Bool) -> SetupLink? {
        guard isConfigured, let portNumber = Int(port), SetupLink.isPlausibleHost(host) else { return nil }
        return SetupLink(host: host, port: portNumber, useTLS: useTLS, username: username,
                         password: includePassword ? KeychainStore.read(Keys.password) : nil, pinnedFingerprint: useTLS ? pinnedFingerprint : nil)
    }

    /// Trusts the certificate with this fingerprint (as shown to the user) and reconnects.
    func trust(fingerprint: String) {
        guard let pin = CertificateFingerprint.normalized(fingerprint) else { return }
        UserDefaults.standard.set(pin, forKey: Keys.pin)
        restart()
    }

    func forgetTrustedCertificate() {
        UserDefaults.standard.removeObject(forKey: Keys.pin)
        restart()
    }

    func restart() {
        client?.disconnect(); client = nil
        devices = [:]; schedules = [:]
        start()
    }

    private func clientStateChanged(_ state: MQTTClient.State) {
        DebugLog.log("broker state -> \(state)")
        switch state {
        case .connected: connection = .connected; connectedSince = Date(); sharedInfo = nil                    // a fresh connection: check again whether the broker holds the details
        case .connecting: connection = .connecting
        case .failed(let message): connection = .failed(message); markOffline()
        case .needsTrust(let fingerprint): connection = .needsTrust(fingerprint: fingerprint); markOffline()
        case .disconnected: connection = isConfigured ? .connecting : .notConfigured; connectedSince = nil
        }
    }

    private func markOffline() {
        for mac in devices.keys { devices[mac]?.online = nil }
    }

    // MARK: Messages in

    private func received(_ topic: String, _ payload: Data) {
        guard let message = AromaTopics.parse(topic: topic, payload: payload) else { return }
        switch message {
        case .availability(let mac, let online): DebugLog.log("availability \(online)"); devices[mac, default: DeviceState()].online = online
        case .diffuser(let mac, let on): devices[mac, default: DeviceState()].diffuserOn = on; settle("diffuser", mac: mac, value: on)
        case .fan(let mac, let on): devices[mac, default: DeviceState()].fanOn = on; settle("fan", mac: mac, value: on)
        case .info(let mac, let payload):
            if let info = DeviceInfo(payload: payload) { deviceInfos[mac] = info; DeviceInfoCache.save(info) }
        case .cycle(let mac, let payload):
            if let cycle = LiveCycle(payload: payload) { liveCycles[mac] = cycle }
        case .scheduleDay(let mac, let day, let schedule):
            if schedules[mac]?[day] != schedule { DebugLog.log("schedule day \(day) changed") }
            schedules[mac, default: [:]][day] = schedule
            if mac == selectedMAC { checkPendingSave() }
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

// MARK: - Schedule over Wi-Fi (through the bridge)

extension WiFiController: ScheduleSource {
    var weekSchedule: WeekSchedule? {
        guard let mac = selectedMAC, let days = schedules[mac], days.count == WeekSchedule.dayCount else { return nil }
        return WeekSchedule(days: (0..<WeekSchedule.dayCount).map { days[$0]! })
    }
    var scheduleSaveResult: ScheduleSaveResult? { saveResult }
    var waitingHint: String { "Waiting for the schedule from the bridge. This needs bridge version 0.1.9 or newer." }

    func requestSchedule() {
        guard let mac = selectedMAC else { return }
        client?.publish(AromaTopics.scheduleRefresh(mac: mac), "1")
    }

    func clearSaveResult() { saveResult = nil }

    /// Sends the change to the bridge and waits for the bridge to publish the schedule it read back from the diffuser.
    func saveSchedule(_ day: DaySchedule, dayMask: UInt8) {
        guard connection == .connected, let mac = selectedMAC else { saveResult = .failed("Not connected to the broker."); return }
        saveToken += 1
        let token = saveToken
        pendingSave = (dayMask, day, token)
        saveResult = .saving
        if schedulesMatch(day, dayMask) { saveResult = .saved; pendingSave = nil; return }      // nothing to change
        client?.publish(AromaTopics.scheduleSet(mac: mac), AromaTopics.scheduleSetPayload(dayMask: dayMask, day: day))
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(15))
            if let pending = self.pendingSave, pending.token == token {
                self.saveResult = .failed("The diffuser did not confirm the change. Check the bridge is running, then look at the schedule again.")
                self.pendingSave = nil
            }
        }
    }

    private func schedulesMatch(_ day: DaySchedule, _ mask: UInt8) -> Bool {
        guard let mac = selectedMAC, let days = schedules[mac] else { return false }
        return (0..<WeekSchedule.dayCount).allSatisfy { mask & WeekSchedule.mask(forDay: $0) == 0 || days[$0] == day }
    }

    private func checkPendingSave() {
        guard let pending = pendingSave, schedulesMatch(pending.day, pending.mask) else { return }
        saveResult = .saved
        pendingSave = nil
    }
}
