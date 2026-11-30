import Foundation

/// The small part of MQTT 3.1.1 the app needs: build CONNECT / SUBSCRIBE / PUBLISH / PINGREQ / DISCONNECT, and parse what a broker sends back.
/// Pure data in, pure data out, so it can be tested without a network.
enum MQTT {
    // MARK: Building packets

    static func connect(clientID: String, username: String?, password: String?, keepAlive: UInt16) -> Data {
        var flags: UInt8 = 0x02                                   // clean session
        if username != nil { flags |= 0x80 }
        if password != nil { flags |= 0x40 }
        var body = string("MQTT") + [0x04, flags] + [UInt8(keepAlive >> 8), UInt8(keepAlive & 0xFF)] + string(clientID)
        if let username { body += string(username) }
        if let password { body += string(password) }
        return packet(0x10, body)
    }

    static func subscribe(packetID: UInt16, filters: [String]) -> Data {
        var body: [UInt8] = [UInt8(packetID >> 8), UInt8(packetID & 0xFF)]
        for filter in filters { body += string(filter) + [0x00] }      // QoS 0: messages arrive without needing acknowledgements
        return packet(0x82, body)
    }

    static func publish(topic: String, payload: Data, retain: Bool = false) -> Data {
        packet(0x30 | (retain ? 1 : 0), string(topic) + [UInt8](payload))
    }

    static let pingRequest = Data([0xC0, 0x00])
    static let disconnect = Data([0xE0, 0x00])

    // MARK: Parsing what the broker sends

    enum Incoming: Equatable {
        case connectAck(returnCode: UInt8)
        case publish(topic: String, payload: Data, qos: UInt8, packetID: UInt16?)
        case subscribeAck
        case pingResponse
        case other(type: UInt8)
    }

    /// Feed it bytes as they arrive from the network (in any size pieces); it returns each complete packet.
    struct Parser {
        private var buffer: [UInt8] = []

        mutating func feed(_ data: Data) -> [Incoming] {
            buffer.append(contentsOf: data)
            var packets: [Incoming] = []
            while let (header, body, consumed) = Self.next(in: buffer) {
                buffer.removeFirst(consumed)
                packets.append(Self.decode(header: header, body: body))
            }
            return packets
        }

        private static func next(in b: [UInt8]) -> (UInt8, [UInt8], Int)? {
            guard b.count >= 2 else { return nil }
            var length = 0, multiplier = 1, index = 1
            while true {
                guard index < b.count else { return nil }
                let byte = Int(b[index]); index += 1
                length += (byte & 0x7F) * multiplier
                if byte & 0x80 == 0 { break }
                multiplier *= 128
                if multiplier > 128 * 128 * 128 { return nil }
            }
            guard b.count >= index + length else { return nil }
            return (b[0], Array(b[index..<index + length]), index + length)
        }

        private static func decode(header: UInt8, body: [UInt8]) -> Incoming {
            switch header >> 4 {
            case 2: return .connectAck(returnCode: body.count >= 2 ? body[1] : 0xFF)
            case 3:
                guard body.count >= 2 else { return .other(type: 3) }
                let topicLength = Int(body[0]) << 8 | Int(body[1])
                guard body.count >= 2 + topicLength else { return .other(type: 3) }
                let topic = String(decoding: body[2..<2 + topicLength], as: UTF8.self)
                let qos = (header >> 1) & 3
                var offset = 2 + topicLength
                var packetID: UInt16?
                if qos > 0, body.count >= offset + 2 { packetID = UInt16(body[offset]) << 8 | UInt16(body[offset + 1]); offset += 2 }
                return .publish(topic: topic, payload: Data(body[offset...]), qos: qos, packetID: packetID)
            case 9: return .subscribeAck
            case 13: return .pingResponse
            default: return .other(type: header >> 4)
            }
        }
    }

    // MARK: Encoding helpers

    private static func string(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        return [UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes
    }

    private static func packet(_ header: UInt8, _ body: [UInt8]) -> Data {
        var length = body.count
        var encoded: [UInt8] = []
        repeat {
            var byte = UInt8(length % 128); length /= 128
            if length > 0 { byte |= 0x80 }
            encoded.append(byte)
        } while length > 0
        return Data([header] + encoded + body)
    }
}

/// The topics the Home Assistant bridge uses (see bridge/aroma_bridge.py).
enum AromaTopics {
    static let subscriptions = ["aroma/+/availability", "aroma/+/diffuser/state", "aroma/+/fan/state", "aroma/+/schedule/day/+", "aroma/+/cycle", "aroma/+/info"]
    static func command(mac: String, switchName: String) -> String { "aroma/\(mac)/\(switchName)/set" }
    static func scheduleSet(mac: String) -> String { "aroma/\(mac)/schedule/set" }
    static func scheduleRefresh(mac: String) -> String { "aroma/\(mac)/schedule/refresh" }
    /// The retained message that holds what the diffuser says about itself, or nil unless `wifiMAC` is a Wi-Fi address (6 hex pairs, any separators).
    static func infoTopic(wifiMAC: String) -> String? {
        let digits = wifiMAC.lowercased().filter { $0.isHexDigit }
        guard digits.count == 12, wifiMAC.filter({ !$0.isHexDigit && ![":", "-"].contains($0) }).isEmpty else { return nil }
        return "aroma/\(digits)/info"
    }
    static func statusWatch(mac: String) -> String { "aroma/\(mac)/status/watch" }

    /// "<day mask as 2 hex digits>:<the day's 45 bytes as 90 hex digits>", the form the bridge expects.
    static func scheduleSetPayload(dayMask: UInt8, day: DaySchedule) -> String {
        String(format: "%02x:", dayMask) + day.bytes.map { String(format: "%02x", $0) }.joined()
    }

    enum Message: Equatable {
        case availability(mac: String, online: Bool)
        case diffuser(mac: String, on: Bool)
        case fan(mac: String, on: Bool)
        case scheduleDay(mac: String, day: Int, schedule: DaySchedule)
        case cycle(mac: String, payload: Data)
        case info(mac: String, payload: Data)
    }

    /// Turns "aroma/<mac>/fan/state" + "ON" into a typed message; anything else is ignored.
    static func parse(topic: String, payload: Data) -> Message? {
        let parts = topic.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let text = String(decoding: payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard parts.count >= 3, parts[0] == "aroma", parts[1] != "bridge" else { return nil }
        let mac = parts[1]
        if parts.count == 5, parts[2] == "schedule", parts[3] == "day", let day = Int(parts[4]), (0..<WeekSchedule.dayCount).contains(day) {
            guard let bytes = bytes(fromHex: text), let schedule = DaySchedule(bytes: bytes) else { return nil }
            return .scheduleDay(mac: mac, day: day, schedule: schedule)
        }
        switch (parts.count, parts[2]) {
        case (3, "availability"): return .availability(mac: mac, online: text == "online")
        case (4, "diffuser") where parts[3] == "state": return text == "ON" || text == "OFF" ? .diffuser(mac: mac, on: text == "ON") : nil
        case (3, "cycle"): return .cycle(mac: mac, payload: payload)
        case (3, "info"): return .info(mac: mac, payload: payload)
        case (4, "fan") where parts[3] == "state": return text == "ON" || text == "OFF" ? .fan(mac: mac, on: text == "ON") : nil
        default: return nil
        }
    }

    private static func bytes(fromHex text: String) -> [UInt8]? {
        guard text.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            result.append(byte); index = next
        }
        return result
    }
}
