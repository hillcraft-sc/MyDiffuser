import Foundation

/// What the diffuser says about itself: its model code, firmware version, serial number and Wi-Fi address.
/// Read over Bluetooth (replies to read 0d and 0c) or from the bridge's `aroma/<mac>/info` message over Wi-Fi.
/// Anything that is not plain printable text is dropped rather than guessed at.
struct DeviceInfo: Equatable, Sendable, Codable {
    var model: String?
    var firmware: String?
    var serial: String?
    var wifiMAC: String?

    enum CodingKeys: String, CodingKey { case model, firmware, serial, wifiMAC = "wifiMac" }

    init(model: String? = nil, firmware: String? = nil, serial: String? = nil, wifiMAC: String? = nil) {
        self.model = Self.clean(model); self.firmware = Self.clean(firmware); self.serial = Self.clean(serial); self.wifiMAC = Self.clean(wifiMAC)
    }

    var isEmpty: Bool { model == nil && firmware == nil && serial == nil && wifiMAC == nil }

    /// Fields in `other` replace ours; fields it lacks leave ours alone (a partial update never erases what we know).
    func merging(_ other: DeviceInfo?) -> DeviceInfo {
        guard let other else { return self }
        return DeviceInfo(model: other.model ?? model, firmware: other.firmware ?? firmware, serial: other.serial ?? serial, wifiMAC: other.wifiMAC ?? wifiMAC)
    }

    /// Plain printable ASCII, 1 to 64 characters, after trimming; otherwise nil.
    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, trimmed.unicodeScalars.allSatisfy({ (32..<127).contains($0.value) }) else { return nil }
        return trimmed
    }

    // MARK: From the diffuser over Bluetooth

    /// Reply to read 0d. Observed as 57 bytes: a 20-byte model, a 20-byte firmware, 2 bytes not understood, a 15-character serial (fields padded with zeros).
    /// A shorter reply (another model?) gives only the fields that fit.
    init?(infoBlock bytes: [UInt8]) {
        guard bytes.count >= 40 else { return nil }
        func text(_ range: Range<Int>) -> String? {
            let field = bytes[range].prefix { $0 != 0 }
            return field.isEmpty ? nil : String(bytes: field, encoding: .ascii)
        }
        let info = DeviceInfo(model: text(0..<20), firmware: text(20..<40), serial: bytes.count >= 57 ? text(42..<57) : nil)
        guard !info.isEmpty else { return nil }
        self = info
    }

    /// Reply to read 0c: the diffuser's Wi-Fi address as six bytes.
    init?(addressBlock bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.init(wifiMAC: bytes.map { String(format: "%02x", $0) }.joined(separator: ":"))
    }

    // MARK: From the bridge over Wi-Fi

    /// The bridge's JSON: {"model": …, "firmware": …, "serial": …, "wifiMac": …}. Extra or odd fields are ignored.
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return nil }
        let info = DeviceInfo(model: object["model"] as? String, firmware: object["firmware"] as? String,
                              serial: object["serial"] as? String, wifiMAC: object["wifiMac"] as? String)
        guard !info.isEmpty else { return nil }
        self = info
    }

    // MARK: Sharing it

    /// The message a phone stores on the broker, in the bridge's own format: {"firmware":…,"model":…,"serial":…,"wifiMac":…} with only the fields we have.
    var sharePayload: String? {
        var object: [String: String] = [:]
        if let model { object["model"] = model }
        if let firmware { object["firmware"] = firmware }
        if let serial { object["serial"] = serial }
        if let wifiMAC { object["wifiMac"] = wifiMAC }
        guard !object.isEmpty, let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Should this phone store its details on the broker? Yes when it knows the diffuser's address and model, and the broker does not already hold all of it
    /// (so a phone never repeats what is there, and two phones never trade the same message back and forth).
    func needsSharing(brokerHas: DeviceInfo?) -> Bool {
        guard wifiMAC != nil, model != nil else { return false }
        guard let brokerHas else { return true }
        return brokerHas.merging(self) != brokerHas
    }

    /// Details this phone only *remembers* (not read this session) may be out of date, so they are offered to the broker only when it holds nothing at all, and only
    /// after the connection has been up long enough for the broker's own copy (a retained message) to have arrived: never over a newer copy another phone stored.
    static func rememberedDetailsMaySeedBroker(brokerHas: DeviceInfo?, secondsConnected: TimeInterval) -> Bool {
        brokerHas == nil && secondsConnected >= 5
    }

    // MARK: Showing it

    /// "123456789012345" -> "•••••••••••2345": hidden except the last few characters, so a screenshot does not give the whole value away.
    static func hidden(_ text: String, showingLast count: Int = 4) -> String {
        guard text.count > count else { return String(repeating: "•", count: text.count) }
        return String(repeating: "•", count: text.count - count) + text.suffix(count)
    }

    var displayAddress: String? { wifiMAC?.uppercased() }

    #if DEBUG
    /// Made-up values for demo mode and screenshots.
    static let demo = DeviceInfo(model: "A6/Pro300_2_SEG", firmware: "V1.0.20250419", serial: "123456789012345", wifiMAC: "aa:bb:cc:dd:ee:ff")
    #endif
}

/// The last details seen, kept so the Settings screen can show them while the diffuser is out of reach.
enum DeviceInfoCache {
    private static let key = "device.info"

    static func load() -> DeviceInfo? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(DeviceInfo.self, from: data)
    }

    static func save(_ info: DeviceInfo) {
        let merged = (load() ?? DeviceInfo()).merging(info)
        if let data = try? JSONEncoder().encode(merged) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}
