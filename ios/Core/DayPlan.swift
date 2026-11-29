import Foundation

/// One period of the day when the diffuser runs its spray cycle.
/// The diffuser stores five fixed "slots" per day; a window is a slot that is in use. Slots that are unused (start equals end) never show up.
struct TimeWindow: Equatable, Identifiable, Sendable {
    let slot: Int                       // which of the day's five slots holds it
    var id: Int { slot }
    var startMinutes: Int               // minutes since midnight
    var endMinutes: Int
    var isEnabled: Bool
    var spraySeconds: Int
    var pauseSeconds: Int

    var durationMinutes: Int { max(0, endMinutes - startMinutes) }
}

/// What a window does, without saying which of the diffuser's slots holds it.
struct WindowSpec: Hashable, Sendable {
    var startMinutes: Int
    var endMinutes: Int
    var isEnabled: Bool
    var spraySeconds: Int
    var pauseSeconds: Int

    init(startMinutes: Int, endMinutes: Int, isEnabled: Bool, spraySeconds: Int, pauseSeconds: Int) {
        self.startMinutes = startMinutes; self.endMinutes = endMinutes; self.isEnabled = isEnabled
        self.spraySeconds = spraySeconds; self.pauseSeconds = pauseSeconds
    }
    init(_ w: TimeWindow) { self.init(startMinutes: w.startMinutes, endMinutes: w.endMinutes, isEnabled: w.isEnabled, spraySeconds: w.spraySeconds, pauseSeconds: w.pauseSeconds) }
}

/// A day's schedule as a list of windows, with a way back to the diffuser's five slots that keeps everything it did not touch.
struct DayPlan: Equatable, Sendable {
    static let maxWindows = DaySchedule.slotCount
    static let minutesPerDay = 24 * 60
    static let defaultSpray = 10
    static let defaultPause = 60

    private(set) var windows: [TimeWindow]
    private let base: DaySchedule

    init(_ day: DaySchedule) {
        base = day
        windows = day.slots.enumerated().compactMap { index, slot in
            let start = slot.startHour * 60 + slot.startMinute
            let end = slot.endHour * 60 + slot.endMinute
            guard start != end else { return nil }                 // unused slot
            return TimeWindow(slot: index, startMinutes: start, endMinutes: end, isEnabled: slot.isEnabled,
                              spraySeconds: slot.spraySeconds, pauseSeconds: slot.pauseSeconds)
        }.sorted { ($0.startMinutes, $0.slot) < ($1.startMinutes, $1.slot) }
    }

    // MARK: Editing

    var canAddWindow: Bool { windows.count < Self.maxWindows }

    /// Adds a window (09:00-17:00 with the cycle of the first existing window) in an unused slot. Returns it, or nil when all five slots are in use.
    @discardableResult
    mutating func addWindow() -> TimeWindow? {
        let used = Set(windows.map(\.slot))
        let free = (0..<Self.maxWindows).filter { !used.contains($0) }
        // Prefer a slot that is already switched off, so a leftover "enabled but empty" slot is not disturbed unless it must be.
        guard let slot = free.first(where: { !base.slots[$0].isEnabled }) ?? free.first else { return nil }
        let model = windows.first
        let window = TimeWindow(slot: slot, startMinutes: 9 * 60, endMinutes: 17 * 60, isEnabled: true,
                                spraySeconds: model?.spraySeconds ?? Self.defaultSpray, pauseSeconds: model?.pauseSeconds ?? Self.defaultPause)
        windows.append(window)
        sortWindows()
        return window
    }

    mutating func removeWindow(slot: Int) { windows.removeAll { $0.slot == slot } }

    mutating func update(slot: Int, _ change: (inout TimeWindow) -> Void) {
        guard let index = windows.firstIndex(where: { $0.slot == slot }) else { return }
        change(&windows[index])
    }

    mutating func sortWindows() { windows.sort { ($0.startMinutes, $0.slot) < ($1.startMinutes, $1.slot) } }

    func window(slot: Int) -> TimeWindow? { windows.first { $0.slot == slot } }

    /// This day with its windows replaced by `specs`. A spec identical to an existing window keeps that window's slot (and so its exact bytes);
    /// the rest reuse the slots of windows that went away, then free slots. Returns nil if the day cannot hold that many windows.
    func replacing(with specs: [WindowSpec]) -> DayPlan? {
        guard specs.count <= Self.maxWindows else { return nil }
        var result = self
        var remaining = specs
        var keptSlots = Set<Int>()
        for w in windows {                                           // 1. keep windows that are unchanged
            if let i = remaining.firstIndex(of: WindowSpec(w)) { remaining.remove(at: i); keptSlots.insert(w.slot) }
        }
        var available = windows.map(\.slot).filter { !keptSlots.contains($0) }                  // 2. slots of windows that went away
        let used = Set(windows.map(\.slot))
        let free = (0..<Self.maxWindows).filter { !used.contains($0) }
        available += free.filter { !base.slots[$0].isEnabled } + free.filter { base.slots[$0].isEnabled }   // 3. free slots, switched-off ones first
        result.windows = windows.filter { keptSlots.contains($0.slot) }
        for spec in remaining {
            guard !available.isEmpty else { return nil }
            result.windows.append(TimeWindow(slot: available.removeFirst(), startMinutes: spec.startMinutes, endMinutes: spec.endMinutes,
                                             isEnabled: spec.isEnabled, spraySeconds: spec.spraySeconds, pauseSeconds: spec.pauseSeconds))
        }
        result.sortWindows()
        return result
    }

    // MARK: Checking

    /// Human-readable problems that would make the schedule wrong or ambiguous. Empty means it is fine to save.
    var issues: [String] {
        var problems: [String] = []
        for w in windows where w.endMinutes <= w.startMinutes {
            let hint = w.endMinutes == 0 ? " To run until the end of the day, end it at 11:59 PM." : ""
            problems.append("A window ends at \(TimeText.string(minutes: w.endMinutes)), which is not after its start at \(TimeText.string(minutes: w.startMinutes)).\(hint)")
        }
        let active = windows.filter { $0.isEnabled && $0.endMinutes > $0.startMinutes }.sorted { $0.startMinutes < $1.startMinutes }
        for (a, b) in zip(active, active.dropFirst()) where a.endMinutes > b.startMinutes {
            problems.append("The windows \(TimeText.range(a)) and \(TimeText.range(b)) overlap.")
        }
        for w in windows where !(1...3600).contains(w.spraySeconds) || !(1...65535).contains(w.pauseSeconds) {
            problems.append("A spray or pause time is out of range.")
            break
        }
        return problems
    }

    var isValid: Bool { issues.isEmpty }

    // MARK: Back to the diffuser's format

    /// The day as the diffuser's five slots: windows go into their own slots; a removed window becomes an empty, switched-off slot;
    /// unused slots and any flag bits this app does not understand stay exactly as they were read.
    func toDaySchedule() -> DaySchedule {
        var slots = base.slots
        for index in 0..<Self.maxWindows {
            if let w = window(slot: index) {
                var slot = slots[index]
                slot.startHour = w.startMinutes / 60; slot.startMinute = w.startMinutes % 60
                slot.endHour = w.endMinutes / 60; slot.endMinute = w.endMinutes % 60
                if slot.flags & 0xF0 == 0 { slot.flags |= 0x10 }              // the diffuser's own slots always carry this bit
                slot.isEnabled = w.isEnabled
                slot.spraySeconds = w.spraySeconds; slot.pauseSeconds = w.pauseSeconds
                slots[index] = slot
            } else if slots[index].startHour * 60 + slots[index].startMinute != slots[index].endHour * 60 + slots[index].endMinute {
                slots[index].startHour = 0; slots[index].startMinute = 0; slots[index].endHour = 0; slots[index].endMinute = 0
                slots[index].isEnabled = false                                 // a window the user removed
            }
        }
        return DaySchedule(slots: slots)
    }

    /// True when the plan, written back, would differ from what was read.
    var hasChanges: Bool { toDaySchedule() != base }

    // MARK: Summaries

    var enabledWindows: [TimeWindow] { windows.filter(\.isEnabled) }
}

/// Times and durations as text for the screens.
enum TimeText {
    static func string(minutes: Int) -> String {
        let clamped = min(max(minutes, 0), DayPlan.minutesPerDay - 1)
        var parts = DateComponents(); parts.hour = clamped / 60; parts.minute = clamped % 60
        guard let date = Calendar.current.date(from: parts) else { return String(format: "%02d:%02d", clamped / 60, clamped % 60) }
        return date.formatted(date: .omitted, time: .shortened)
    }

    static func range(_ w: TimeWindow) -> String { "\(string(minutes: w.startMinutes)) to \(string(minutes: w.endMinutes))" }

    static func duration(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60, rest = seconds % 60
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }
}

extension WeekSchedule {
    /// Monday-first index of today (0 = Monday ... 6 = Sunday).
    static func todayIndex(_ date: Date = Date(), calendar: Calendar = .current) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7           // Calendar: 1 = Sunday ... 7 = Saturday
    }

    static let fullDayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    static let weekdayIndexes: Set<Int> = [0, 1, 2, 3, 4]
    static let weekendIndexes: Set<Int> = [5, 6]
    static func mask(forDays days: Set<Int>) -> UInt8 { days.reduce(0) { $0 | mask(forDay: $1) } }
}
