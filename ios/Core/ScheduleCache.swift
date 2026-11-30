import Foundation

/// Remembers the last schedule seen, so the Schedule tab has something to show when the diffuser cannot be reached.
enum ScheduleCache {
    private static let key = "schedule.cache.v1"

    static func load() -> WeekSchedule? {
        guard let text = UserDefaults.standard.string(forKey: key) else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex), let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte); index = next
        }
        return WeekSchedule(bytes: bytes)
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    static func save(_ week: WeekSchedule) {
        let hex = week.days.flatMap(\.bytes).map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(hex, forKey: key)
    }
}

extension WeekSchedule {
    var bytes: [UInt8] { days.flatMap(\.bytes) }
}
