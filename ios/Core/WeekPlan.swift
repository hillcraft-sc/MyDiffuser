import Foundation

/// One schedule the way a person thinks of it: times, a spray cycle, and the days it runs on (like an alarm).
struct ScheduleEntry: Equatable, Identifiable, Sendable {
    /// Stable: built from what the schedule IS (times, cycle, days), so rebuilding the list from the same week gives the same ids.
    /// (Random ids made the editor lose track of which schedule it was editing whenever the screen refreshed.)
    var id: String
    var startMinutes: Int
    var endMinutes: Int
    var isEnabled: Bool
    var spraySeconds: Int
    var pauseSeconds: Int
    var days: Set<Int>                                 // 0 = Monday ... 6 = Sunday

    var spec: WindowSpec { WindowSpec(startMinutes: startMinutes, endMinutes: endMinutes, isEnabled: isEnabled, spraySeconds: spraySeconds, pauseSeconds: pauseSeconds) }

    init(id: String? = nil, startMinutes: Int, endMinutes: Int, isEnabled: Bool, spraySeconds: Int, pauseSeconds: Int, days: Set<Int>) {
        self.startMinutes = startMinutes; self.endMinutes = endMinutes; self.isEnabled = isEnabled
        self.spraySeconds = spraySeconds; self.pauseSeconds = pauseSeconds; self.days = days
        self.id = id ?? Self.makeID(startMinutes, endMinutes, isEnabled, spraySeconds, pauseSeconds, days)
    }

    static func makeID(_ start: Int, _ end: Int, _ enabled: Bool, _ spray: Int, _ pause: Int, _ days: Set<Int>) -> String {
        "\(start)-\(end)-\(enabled ? 1 : 0)-\(spray)-\(pause)-" + days.sorted().map(String.init).joined(separator: ",")
    }

    /// Same schedule by content (times, cycle, days), whatever its id says.
    func sameContent(as other: ScheduleEntry) -> Bool { spec == other.spec && days == other.days }

    /// A new schedule that starts in the first free hour or more after 6 AM (so it does not overlap what is already there), for every day.
    /// If there is no free hour, it starts at 9 AM and the editor explains the clash.
    static func newEntry(avoiding plan: WeekPlan? = nil) -> ScheduleEntry {
        var entry = ScheduleEntry(id: "new-" + UUID().uuidString, startMinutes: 9 * 60, endMinutes: 17 * 60, isEnabled: true,
                                  spraySeconds: DayPlan.defaultSpray, pauseSeconds: DayPlan.defaultPause, days: Set(0..<7))
        guard let plan else { return entry }
        let busy = plan.entries.filter { $0.isEnabled && $0.endMinutes > $0.startMinutes }.map { ($0.startMinutes, $0.endMinutes) }.sorted { $0.0 < $1.0 }
        let lastMinute = DayPlan.minutesPerDay - 1
        // Prefer starting right after the latest existing schedule ends; otherwise the first free gap of an hour or more after 6 AM.
        if let latestEnd = busy.map(\.1).max(), lastMinute - latestEnd >= 60 {
            entry.startMinutes = latestEnd; entry.endMinutes = min(latestEnd + 120, lastMinute)
        } else {
            var cursor = 6 * 60
            for (start, end) in busy {
                if start - cursor >= 60 { break }                    // found a free gap of an hour or more before this schedule
                cursor = max(cursor, end)
            }
            if let next = busy.first(where: { $0.0 > cursor })?.0, next - cursor >= 60 {
                entry.startMinutes = cursor; entry.endMinutes = min(cursor + 60, next)
            }                                                        // otherwise keep 9-5 and let the editor explain the clash
        }
        return entry
    }

    var timeText: String { "\(TimeText.string(minutes: startMinutes)) – \(TimeText.string(minutes: endMinutes))" }
    var cycleText: String { "spray \(TimeText.duration(seconds: spraySeconds)) · rest \(TimeText.duration(seconds: pauseSeconds))" }

    var daysText: String { WeekSchedule.daysText(days) }
}

/// What has to be written to the diffuser: one day's five slots, for each day that should hold it.
struct DayChange: Equatable, Sendable {
    let block: DaySchedule
    let days: Set<Int>
    var mask: UInt8 { WeekSchedule.mask(forDays: days) }
}

/// The whole week as a list of schedules. Windows that are identical on several days are shown as one schedule on those days.
/// Turning the list back into the diffuser's per-day slots touches only the days (and slots) that really changed.
struct WeekPlan: Equatable, Sendable {
    private(set) var entries: [ScheduleEntry]
    private let base: WeekSchedule

    init(_ week: WeekSchedule) {
        base = week
        var order: [WindowSpec] = []
        var daysBySpec: [WindowSpec: Set<Int>] = [:]
        for day in 0..<WeekSchedule.dayCount {
            for window in DayPlan(week.days[day]).windows {
                let spec = WindowSpec(window)
                if daysBySpec[spec] == nil { order.append(spec) }
                daysBySpec[spec, default: []].insert(day)
            }
        }
        entries = order.map { spec in
            ScheduleEntry(startMinutes: spec.startMinutes, endMinutes: spec.endMinutes, isEnabled: spec.isEnabled,
                          spraySeconds: spec.spraySeconds, pauseSeconds: spec.pauseSeconds, days: daysBySpec[spec] ?? [])
        }
        .sorted { ($0.startMinutes, $0.days.min() ?? 0, $0.endMinutes) < ($1.startMinutes, $1.days.min() ?? 0, $1.endMinutes) }
    }

    // MARK: Editing

    private static func isSame(_ entry: ScheduleEntry, as original: ScheduleEntry) -> Bool { entry.id == original.id || entry.sameContent(as: original) }

    /// Replaces `original` (matched by id, or failing that by content) with `updated`; with no original, adds `updated`.
    mutating func replace(_ original: ScheduleEntry?, with updated: ScheduleEntry) {
        if let original { entries.removeAll { Self.isSame($0, as: original) } }
        entries.append(updated)
        entries.sort { ($0.startMinutes, $0.days.min() ?? 0, $0.endMinutes) < ($1.startMinutes, $1.days.min() ?? 0, $1.endMinutes) }
    }

    mutating func remove(_ original: ScheduleEntry) { entries.removeAll { Self.isSame($0, as: original) } }

    // MARK: Checking

    /// Problems with `candidate` (a new schedule, or `original` after editing) against everything else. Empty means it can be saved.
    func issues(for candidate: ScheduleEntry, replacing original: ScheduleEntry? = nil) -> [String] {
        var problems: [String] = []
        if candidate.days.isEmpty { problems.append("Choose at least one day.") }
        if candidate.endMinutes <= candidate.startMinutes {
            let hint = candidate.endMinutes == 0 ? " To run until the end of the day, end it at 11:59 PM." : ""
            problems.append("It has to end after it starts.\(hint)")
        }
        let others = entries.filter { other in
            if other.id == candidate.id { return false }
            if let original, Self.isSame(other, as: original) { return false }
            return true
        }
        if candidate.isEnabled, candidate.endMinutes > candidate.startMinutes {
            for other in others where other.isEnabled && other.endMinutes > other.startMinutes {
                let shared = candidate.days.intersection(other.days)
                if !shared.isEmpty, candidate.startMinutes < other.endMinutes, other.startMinutes < candidate.endMinutes {
                    problems.append("It overlaps another schedule (\(other.timeText)) on \(WeekSchedule.daysText(shared)). Change its times or days, or edit that schedule instead.")
                    break
                }
            }
        }
        for day in candidate.days where others.filter({ $0.days.contains(day) }).count + 1 > DayPlan.maxWindows {
            problems.append("\(WeekSchedule.fullDayNames[day]) already has \(DayPlan.maxWindows) schedules, which is the most the diffuser can hold in a day.")
            break
        }
        if !(1...3600).contains(candidate.spraySeconds) || !(1...65535).contains(candidate.pauseSeconds) { problems.append("The spray or rest time is out of range.") }
        return problems
    }

    // MARK: Writing

    private func specs(forDay day: Int) -> [WindowSpec] { entries.filter { $0.days.contains(day) }.map(\.spec) }

    /// The diffuser's days after applying this list, or nil if some day cannot hold its windows.
    func resultingDays() -> [DaySchedule]? {
        var days: [DaySchedule] = []
        for day in 0..<WeekSchedule.dayCount {
            guard let plan = DayPlan(base.days[day]).replacing(with: specs(forDay: day)) else { return nil }
            days.append(plan.toDaySchedule())
        }
        return days
    }

    /// The writes needed, grouping days that end up identical into one write. Empty when nothing changed.
    func changes() -> [DayChange] {
        guard let days = resultingDays() else { return [] }
        var groups: [[UInt8]: (DaySchedule, Set<Int>)] = [:]
        var order: [[UInt8]] = []
        for day in 0..<WeekSchedule.dayCount where days[day] != base.days[day] {
            let key = days[day].bytes
            if groups[key] == nil { order.append(key); groups[key] = (days[day], []) }
            groups[key]?.1.insert(day)
        }
        return order.compactMap { key in groups[key].map { DayChange(block: $0.0, days: $0.1) } }
    }

    var hasChanges: Bool { !changes().isEmpty }
}

extension WeekSchedule {
    static func daysText(_ days: Set<Int>) -> String {
        if days.count == 7 { return "Every day" }
        if days == weekdayIndexes { return "Weekdays" }
        if days == weekendIndexes { return "Weekends" }
        if days.isEmpty { return "No days" }
        var runs: [[Int]] = []                                      // consecutive days collapse: Mon, Tue, Wed, Thu -> Mon–Thu
        for day in days.sorted() {
            if let last = runs.last?.last, last + 1 == day { runs[runs.count - 1].append(day) } else { runs.append([day]) }
        }
        return runs.map { run in
            run.count >= 3 ? "\(dayNames[run[0]])–\(dayNames[run[run.count - 1]])" : run.map { dayNames[$0] }.joined(separator: ", ")
        }.joined(separator: ", ")
    }

    static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let dayInitials = ["M", "T", "W", "T", "F", "S", "S"]

    /// The days in the order the user's calendar starts the week (Sunday first in the US, Monday first in much of Europe).
    static func displayOrder(calendar: Calendar = .current) -> [Int] {
        let first = (calendar.firstWeekday + 5) % 7                 // Calendar: 1 = Sunday; ours: 0 = Monday
        return (0..<7).map { (first + $0) % 7 }
    }
}
