import Foundation

/// Where the diffuser is in its spray/rest cycle right now, as reported by the bridge (Wi-Fi only: over Bluetooth the diffuser refuses the status read).
/// The bridge sends `{"phase":"spray","left":6}`; `left` is the seconds left in that phase when the message was sent.
struct LiveCycle: Equatable, Sendable {
    enum Phase: String, Sendable { case spray, rest, idle }

    var phase: Phase
    var left: Int
    var receivedAt: Date

    /// A reading older than this is not shown: better to fall back to the schedule than to show a countdown that has stopped updating.
    static let freshFor: TimeInterval = 5

    init(phase: Phase, left: Int, receivedAt: Date = Date()) { self.phase = phase; self.left = left; self.receivedAt = receivedAt }

    /// nil unless the payload is the expected JSON with a known phase and a sensible number of seconds.
    init?(payload: Data, receivedAt: Date = Date()) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let name = object["phase"] as? String, let phase = Phase(rawValue: name) else { return nil }
        let left = object["left"] as? Int ?? 0
        guard (0...7200).contains(left) else { return nil }
        self.init(phase: phase, left: left, receivedAt: receivedAt)
    }

    func isFresh(at now: Date) -> Bool { now.timeIntervalSince(receivedAt) <= Self.freshFor }

    /// The countdown, kept ticking between readings (the bridge sends one a second while the screen is open).
    func secondsLeft(at now: Date) -> Int { max(0, left - Int(max(0, now.timeIntervalSince(receivedAt)))) }

    /// nil when idle (nothing to show).
    func display(at now: Date) -> (title: String, detail: String)? {
        let seconds = secondsLeft(at: now)
        switch phase {
        case .spray: return ("Spraying", "\(seconds) s left")
        case .rest: return ("Resting", "Sprays again in " + Self.clock(seconds))
        case .idle: return nil
        }
    }

    /// The live line for the Control screen, or nil when the schedule line should be shown instead. The live phase is trusted only when the reading is
    /// fresh, not idle, and the schedule says a window is open now: we have not seen what the diffuser reports outside a window.
    static func headline(live: LiveCycle?, schedule: CycleStatus, now: Date) -> (title: String, detail: String)? {
        guard let live, live.isFresh(at: now), let line = live.display(at: now) else { return nil }
        guard case .active = schedule else { return nil }
        return line
    }

    /// 80 -> "1:20", 45 -> "45 s".
    static func clock(_ seconds: Int) -> String {
        seconds >= 60 ? String(format: "%d:%02d", seconds / 60, seconds % 60) : "\(seconds) s"
    }
}
