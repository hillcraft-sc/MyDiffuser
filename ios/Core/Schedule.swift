import Foundation

/// One time window in a day's schedule (9 bytes on the wire):
///   start hour, start minute, end hour, end minute, flags, spray seconds (16-bit big-endian), pause seconds (16-bit big-endian)
/// Bit 0 of the flags is "enabled"; the other bits are kept exactly as read.
struct ScheduleSlot: Equatable, Sendable {
    static let byteCount = 9

    var startHour: Int
    var startMinute: Int
    var endHour: Int
    var endMinute: Int
    var flags: UInt8
    var spraySeconds: Int
    var pauseSeconds: Int

    var isEnabled: Bool {
        get { flags & 0x01 != 0 }
        set { flags = newValue ? (flags | 0x01) : (flags & ~0x01) }
    }

    init(startHour: Int, startMinute: Int, endHour: Int, endMinute: Int, flags: UInt8, spraySeconds: Int, pauseSeconds: Int) {
        self.startHour = startHour; self.startMinute = startMinute; self.endHour = endHour; self.endMinute = endMinute
        self.flags = flags; self.spraySeconds = spraySeconds; self.pauseSeconds = pauseSeconds
    }

    init?(bytes b: [UInt8]) {
        guard b.count == Self.byteCount else { return nil }
        self.init(startHour: Int(b[0]), startMinute: Int(b[1]), endHour: Int(b[2]), endMinute: Int(b[3]), flags: b[4],
                  spraySeconds: Int(b[5]) << 8 | Int(b[6]), pauseSeconds: Int(b[7]) << 8 | Int(b[8]))
    }

    var bytes: [UInt8] {
        [UInt8(startHour), UInt8(startMinute), UInt8(endHour), UInt8(endMinute), flags,
         UInt8(spraySeconds >> 8 & 0xFF), UInt8(spraySeconds & 0xFF), UInt8(pauseSeconds >> 8 & 0xFF), UInt8(pauseSeconds & 0xFF)]
    }
}

/// Five slots make one day (45 bytes).
struct DaySchedule: Equatable, Sendable {
    static let slotCount = 5
    static let byteCount = slotCount * ScheduleSlot.byteCount

    var slots: [ScheduleSlot]

    init(slots: [ScheduleSlot]) { self.slots = slots }

    init?(bytes b: [UInt8]) {
        guard b.count == Self.byteCount else { return nil }
        let parsed = (0..<Self.slotCount).compactMap { ScheduleSlot(bytes: Array(b[$0 * ScheduleSlot.byteCount..<($0 + 1) * ScheduleSlot.byteCount])) }
        guard parsed.count == Self.slotCount else { return nil }
        slots = parsed
    }

    var bytes: [UInt8] { slots.flatMap(\.bytes) }
}

/// A Bluetooth read of the schedule returns all seven days, 45 bytes each, Monday first. Verified on the device: Sunday is bit 6 (0x40)
/// and the 7th block; Tuesday is bit 1 (0x02) and the 2nd block. Monday, Wednesday...Saturday follow the same pattern.
struct WeekSchedule: Equatable, Sendable {
    static let dayCount = 7
    static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var days: [DaySchedule]

    init(days: [DaySchedule]) { self.days = days }

    init?(bytes b: [UInt8]) {
        guard b.count == Self.dayCount * DaySchedule.byteCount else { return nil }
        let parsed = (0..<Self.dayCount).compactMap { DaySchedule(bytes: Array(b[$0 * DaySchedule.byteCount..<($0 + 1) * DaySchedule.byteCount])) }
        guard parsed.count == Self.dayCount else { return nil }
        days = parsed
    }

    static func mask(forDay index: Int) -> UInt8 { UInt8(1 << index) }
    static let allDaysMask: UInt8 = 0x7F
}
