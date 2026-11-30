import Foundation

/// What the schedule says about right now: the cycle in effect, or the next one. Worked out from the schedule and the clock, never guessed
/// from the diffuser (the diffuser's own spraying/resting phase is separate).
enum CycleStatus: Equatable, Sendable {
    /// Inside an enabled window now: its spray/rest cycle, and the minute (since midnight) it ends.
    case active(spraySeconds: Int, pauseSeconds: Int, untilMinutes: Int)
    /// Nothing on now. The next enabled window: `dayOffset` days from today (0 = later today), its start minute, and its cycle.
    case upcoming(dayOffset: Int, startMinutes: Int, spraySeconds: Int, pauseSeconds: Int)
    /// No enabled window in the next week.
    case none

    static func current(week: WeekSchedule, now: Date = Date(), calendar: Calendar = .current) -> CycleStatus {
        let today = WeekSchedule.todayIndex(now, calendar: calendar)
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)

        for offset in 0...7 {                                           // 7 = the same weekday next week
            let windows = DayPlan(week.days[(today + offset) % 7]).enabledWindows.sorted { $0.startMinutes < $1.startMinutes }
            if offset == 0, let now = windows.first(where: { $0.startMinutes <= minute && minute < $0.endMinutes }) {
                return .active(spraySeconds: now.spraySeconds, pauseSeconds: now.pauseSeconds, untilMinutes: now.endMinutes)
            }
            if let next = windows.first(where: { offset > 0 || $0.startMinutes > minute }) {
                return .upcoming(dayOffset: offset, startMinutes: next.startMinutes, spraySeconds: next.spraySeconds, pauseSeconds: next.pauseSeconds)
            }
        }
        return .none
    }

    /// A short title and detail for the Control screen.
    func display(today: Int = WeekSchedule.todayIndex()) -> (title: String, detail: String) {
        switch self {
        case .active(let spray, let pause, let until):
            return ("Now", "Spray \(TimeText.duration(seconds: spray)), rest \(TimeText.duration(seconds: pause)) · until \(TimeText.string(minutes: until))")
        case .upcoming(let offset, let start, let spray, let pause):
            let day: String
            switch offset {
            case 0: day = "today"
            case 1: day = "tomorrow"
            case 7: day = "next \(WeekSchedule.fullDayNames[today])"
            default: day = WeekSchedule.fullDayNames[(today + offset) % 7]
            }
            return ("Next", "\(TimeText.string(minutes: start)) \(day) · spray \(TimeText.duration(seconds: spray)), rest \(TimeText.duration(seconds: pause))")
        case .none:
            return ("Schedule", "Nothing is scheduled")
        }
    }
}
