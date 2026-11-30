import Foundation

/// A pretend diffuser for "Try the demo": it behaves like a connected one (the switches, the spray cycle and an editable week), entirely in memory.
/// It never touches the network, Bluetooth or anything saved, so someone without a diffuser can look around, and nothing leaks into a real setup.
@MainActor
@Observable
final class DemoScheduleSource: ScheduleSource {
    private(set) var week: WeekSchedule
    private(set) var result: ScheduleSaveResult?
    var weekSchedule: WeekSchedule? { week }
    var scheduleSaveResult: ScheduleSaveResult? { result }
    var waitingHint: String { "Demo data" }
    /// The pretend switches. Both start on, like a diffuser that has just been set up.
    private(set) var status = DiffuserStatus(diffuserOn: true, fanOn: true)
    func setDiffuser(_ on: Bool) { status.diffuserOn = on }
    func setFan(_ on: Bool) { status.fanOn = on }

    init() {
        func hex(_ h: String) -> [UInt8] { stride(from: 0, to: h.count, by: 2).map { UInt8(h[h.index(h.startIndex, offsetBy: $0)...h.index(h.startIndex, offsetBy: $0 + 1)], radix: 16)! } }
        let weekday = DaySchedule(bytes: hex("0900130011000a003c" + "0000000011000a0078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"))!
        // Sunday: two windows, to show a busier day
        let sunday = DaySchedule(bytes: hex("0800090011000f0078" + "1100173b1100050078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"))!
        week = WeekSchedule(days: (0..<6).map { _ in weekday } + [sunday])
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoRefresh") {
            Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    self.week = WeekSchedule(days: self.week.days)          // same data, assigned again: the screen refreshes, as it does live
                }
            }
        }
        #endif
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
