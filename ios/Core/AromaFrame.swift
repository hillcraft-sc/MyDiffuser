import Foundation

/// One message in the diffuser's Bluetooth protocol (see PROTOCOL.md):
///   A5 AA AC | checksum | command | parameter | data… | C5 CC CA
/// The checksum is the XOR of every byte from the command through the last data byte.
struct AromaFrame: Equatable, Sendable {
    enum Command: UInt8, Sendable { case read = 0x52, status = 0x53, write = 0x57 }
    enum Parameter: UInt8, Sendable { case fan = 0x03, diffuser = 0x08, status = 0x09, schedule = 0x15, wifiAddress = 0x0c, deviceInfo = 0x0d }

    static let header: [UInt8] = [0xA5, 0xAA, 0xAC]
    static let trailer: [UInt8] = [0xC5, 0xCC, 0xCA]

    var command: UInt8
    var parameter: UInt8
    var data: [UInt8]

    init(command: UInt8, parameter: UInt8, data: [UInt8] = []) {
        self.command = command; self.parameter = parameter; self.data = data
    }

    init(_ command: Command, _ parameter: Parameter, data: [UInt8] = []) {
        self.init(command: command.rawValue, parameter: parameter.rawValue, data: data)
    }

    func encoded() -> Data {
        let body = [command, parameter] + data
        return Data(Self.header + [body.reduce(0, ^)] + body + Self.trailer)
    }

    // The fan is "on" as 0x10 (not 0x01) in this protocol; the diffuser switch uses 0x01.
    static func setDiffuser(_ on: Bool) -> AromaFrame { AromaFrame(.write, .diffuser, data: [on ? 0x01 : 0x00]) }
    static func setFan(_ on: Bool) -> AromaFrame { AromaFrame(.write, .fan, data: [on ? 0x10 : 0x00]) }
    static func read(_ parameter: Parameter) -> AromaFrame { AromaFrame(.read, parameter) }

    /// Writes one day's five slots to every day in `dayMask` (bit 0 = Monday ... bit 6 = Sunday). The write uses parameter 0x16
    /// even though the read is 0x15 (verified on the device).
    static func writeSchedule(dayMask: UInt8, day: DaySchedule) -> AromaFrame {
        AromaFrame(command: Command.write.rawValue, parameter: 0x16, data: [dayMask] + day.bytes)
    }
}

/// Notifications arrive in small pieces (17 bytes at a time). This puts them back together and
/// returns only frames whose checksum is valid.
struct AromaFrameAssembler: Sendable {
    private var buffer: [UInt8] = []

    mutating func feed(_ chunk: Data) -> [AromaFrame] {
        buffer.append(contentsOf: chunk)
        var frames: [AromaFrame] = []
        while let start = Self.find(AromaFrame.header, in: buffer, from: 0) {
            if start > 0 { buffer.removeFirst(start) }                       // drop noise before a header
            guard let end = Self.find(AromaFrame.trailer, in: buffer, from: AromaFrame.header.count) else { break }
            let inner = Array(buffer[AromaFrame.header.count..<end])         // checksum + body
            buffer.removeFirst(end + AromaFrame.trailer.count)
            guard inner.count >= 3 else { continue }
            let body = Array(inner.dropFirst())
            guard body.reduce(0, ^) == inner[0] else { continue }             // bad checksum: ignore
            frames.append(AromaFrame(command: body[0], parameter: body[1], data: Array(body.dropFirst(2))))
        }
        return frames
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8], from: Int) -> Int? {
        guard hay.count >= needle.count, from <= hay.count - needle.count else { return nil }
        for i in from...(hay.count - needle.count) where Array(hay[i..<(i + needle.count)]) == needle { return i }
        return nil
    }
}

/// What the app knows about the diffuser, built from the frames it sends back.
struct DiffuserStatus: Equatable, Sendable {
    var diffuserOn: Bool?
    var fanOn: Bool?
    var workSeconds: Int?
    var pauseSeconds: Int?
    var schedule: WeekSchedule?
    var info: DeviceInfo?

    mutating func apply(_ frame: AromaFrame) {
        guard frame.command == AromaFrame.Command.read.rawValue || frame.command == AromaFrame.Command.status.rawValue,
              let parameter = AromaFrame.Parameter(rawValue: frame.parameter) else { return }
        switch parameter {
        case .fan:
            if let first = frame.data.first, frame.data.count == 1 { fanOn = first != 0 }
        case .diffuser:
            if let first = frame.data.first, frame.data.count == 1 { diffuserOn = first != 0 }
        case .schedule:
            if let week = WeekSchedule(bytes: frame.data) { schedule = week }
        case .deviceInfo:
            if let found = DeviceInfo(infoBlock: frame.data) { info = (info ?? DeviceInfo()).merging(found) }
        case .wifiAddress:
            if let found = DeviceInfo(addressBlock: frame.data) { info = (info ?? DeviceInfo()).merging(found) }
        case .status:
            // on/off, work seconds (16-bit big-endian), pause seconds (16-bit big-endian), then schedule bytes
            if frame.data.count >= 5 {
                workSeconds = Int(frame.data[1]) << 8 | Int(frame.data[2])
                pauseSeconds = Int(frame.data[3]) << 8 | Int(frame.data[4])
            }
        }
    }
}
