#if DEBUG
import Foundation

/// A fake schedule source used only for looking at the screens in the simulator (launch with `-demo`). It behaves like a connected
/// diffuser: it holds a week in memory and "saves" changes after a short delay.
@MainActor
@Observable
final class DemoScheduleSource: ScheduleSource {
    private(set) var week: WeekSchedule
    private(set) var result: ScheduleSaveResult?
    var weekSchedule: WeekSchedule? { week }
    var scheduleSaveResult: ScheduleSaveResult? { result }
    var waitingHint: String { "Demo data" }

    init() {
        func hex(_ h: String) -> [UInt8] { stride(from: 0, to: h.count, by: 2).map { UInt8(h[h.index(h.startIndex, offsetBy: $0)...h.index(h.startIndex, offsetBy: $0 + 1)], radix: 16)! } }
        let weekday = DaySchedule(bytes: hex("0900130011000a003c" + "0000000011000a0078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"))!
        // Sunday: two windows, to show a busier day
        let sunday = DaySchedule(bytes: hex("0800090011000f0078" + "1100173b1100050078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"))!
        week = WeekSchedule(days: (0..<6).map { _ in weekday } + [sunday])
        if ProcessInfo.processInfo.arguments.contains("-demoRefresh") {
            Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    self.week = WeekSchedule(days: self.week.days)          // same data, assigned again: the screen refreshes, as it does live
                }
            }
        }
    }

    func requestSchedule() {}
    func clearSaveResult() { result = nil }
    func saveSchedule(_ day: DaySchedule, dayMask: UInt8) {
        result = .saving
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.8))
            var days = week.days
            for index in 0..<WeekSchedule.dayCount where dayMask & WeekSchedule.mask(forDay: index) != 0 { days[index] = day }
            week = WeekSchedule(days: days); result = .saved
        }
    }
}
#endif
