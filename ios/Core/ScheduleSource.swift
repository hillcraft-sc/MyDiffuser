import Foundation

enum ScheduleSaveResult: Equatable {
    case saving
    case saved
    case failed(String)
}

/// Where the schedule editor gets its data and sends changes: over Bluetooth or over Wi-Fi.
@MainActor
protocol ScheduleSource: AnyObject {
    var weekSchedule: WeekSchedule? { get }
    var scheduleSaveResult: ScheduleSaveResult? { get }
    /// Shown while the schedule has not arrived yet.
    var waitingHint: String { get }
    func requestSchedule()
    func saveSchedule(_ day: DaySchedule, dayMask: UInt8)
    func clearSaveResult()
}
