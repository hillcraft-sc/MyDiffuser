import Foundation
import Observation

/// Saves a changed schedule to the diffuser: one write at a time, each confirmed by the diffuser's own answer before the next.
@MainActor
@Observable
final class ScheduleController {
    enum State: Equatable {
        case idle
        case saving(step: Int, of: Int)
        case saved
        case failed(String)
    }

    private(set) var state: State = .idle

    func clear() { if case .saving = state { return }; state = .idle }
    func fail(_ message: String) { state = .failed(message) }

    func commit(_ plan: WeekPlan, via source: any ScheduleSource) async {
        if case .saving = state { return }                              // one save at a time
        guard plan.resultingDays() != nil else { state = .failed("Some day would hold more than five schedules."); return }
        let changes = plan.changes()
        guard !changes.isEmpty else { state = .saved; return }
        for (index, change) in changes.enumerated() {
            state = .saving(step: index + 1, of: changes.count)
            source.clearSaveResult()
            source.saveSchedule(change.block, dayMask: change.mask)
            switch await outcome(of: source) {
            case .saved: continue
            case .failed(let message): state = .failed(message); return
            default: state = .failed("The diffuser did not confirm the change."); return
            }
        }
        state = .saved
    }

    private func outcome(of source: any ScheduleSource) async -> ScheduleSaveResult? {
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            switch source.scheduleSaveResult {
            case .saved?: return .saved
            case .failed(let message)?: return .failed(message)
            default: try? await Task.sleep(for: .milliseconds(200))
            }
        }
        return nil
    }
}
