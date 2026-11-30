import Foundation
import Observation
import SwiftUI

/// Chooses how to reach the diffuser. Wi-Fi (through your broker) is preferred because it works from anywhere in the house;
/// Bluetooth is the backup when Wi-Fi is not set up or not reachable. You can also force either one.
@MainActor
@Observable
final class AppModel {
    enum Mode: String, CaseIterable, Identifiable {
        case automatic, wifi, bluetooth
        var id: String { rawValue }
        var title: String { switch self { case .automatic: "Auto"; case .wifi: "Wi-Fi"; case .bluetooth: "Bluetooth" } }
    }
    enum Route { case wifi, bluetooth }

    /// Light or dark look for the app: follow the iPhone's setting (the default), or force one.
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
        /// What to hand to SwiftUI's preferredColorScheme: nil means "follow the phone".
        var colorScheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
        static let storageKey = "appearance"
        /// Anything unreadable or missing falls back to following the phone.
        init(stored: String?) { self = stored.flatMap(Appearance.init(rawValue:)) ?? .system }
    }

    let ble = DiffuserController()
    let wifi = WiFiController()

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "route.mode"); evaluate() }
    }
    var appearance: Appearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Appearance.storageKey) }
    }
    private(set) var route: Route = .bluetooth
    /// The pretend diffuser while "Try the demo" is on. Never remembered between launches, so nobody is left in it by accident.
    private(set) var demo: DemoScheduleSource?
    var isDemo: Bool { demo != nil }

    @ObservationIgnored private var unreachableSince: Date?
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "route.mode") ?? "") ?? .automatic
        appearance = Appearance(stored: UserDefaults.standard.string(forKey: Appearance.storageKey))
        #if DEBUG
        // Simulator testing only: broker details come from a private file in the app's own folder, read once and deleted.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-resetWiFiSettings") { wifi.forgetSettings() }          // tests start from a clean slate, whatever an earlier run left
        let given = args.firstIndex(of: "-debugBrokerFile").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        if let file = given ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("debug-broker.json") {
            if let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
               let host = json["host"], let user = json["user"], let password = json["password"] {
                wifi.save(host: host, port: json["port"] ?? "1883", username: user, password: password, useTLS: json["tls"] == "true")
                try? FileManager.default.removeItem(at: file)
            }
        }
        #endif
        wifi.start()
        route = (mode == .bluetooth || !wifi.isConfigured) ? .bluetooth : .wifi
        applyRoute()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { startDemo() }
        #endif
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.evaluate()
                if let self { self.shareWhatIsKnown() }
            }
        }
    }

    // MARK: The demo

    /// Switches to the pretend diffuser: Bluetooth is stopped and nothing real is read or written until the demo ends.
    func startDemo() {
        demo = DemoScheduleSource()
        ble.deactivate()
    }

    func endDemo() {
        demo = nil
        applyRoute()
    }

    /// Remembers the last schedule seen for the Schedule tab. Never the demo's: pretend data must not become a real user's "last schedule seen".
    func rememberSchedule(_ week: WeekSchedule) {
        if isDemo { return }
        ScheduleCache.save(week)
    }

    // MARK: Choosing a route

    private func evaluate() {
        if isDemo { return }                      // the route is not used during the demo
        let desired: Route
        switch mode {
        case .wifi: desired = .wifi
        case .bluetooth: desired = .bluetooth
        case .automatic:
            if !wifi.isConfigured { desired = .bluetooth }
            else if wifi.isOnline { unreachableSince = nil; desired = .wifi }
            else {
                if unreachableSince == nil { unreachableSince = Date() }
                // Give Wi-Fi a few seconds (longer once it has been working) before falling back to Bluetooth.
                let patience: TimeInterval = route == .wifi ? 12 : 8
                desired = Date().timeIntervalSince(unreachableSince ?? Date()) > patience ? .bluetooth : route
            }
        }
        if desired != route {
            DebugLog.log("route \(route) -> \(desired) (mode \(mode), wifi configured=\(wifi.isConfigured) online=\(wifi.isOnline) connection=\(wifi.connection))")
            route = desired; applyRoute()
        }
    }

    private func applyRoute() {
        switch route {
        case .bluetooth: ble.activate()
        case .wifi: ble.deactivate()
        }
    }

    // MARK: What the screen shows and does

    var status: DiffuserStatus { demo?.status ?? (route == .wifi ? wifi.status : ble.status) }
    func setDiffuser(_ on: Bool) {
        if let demo { demo.setDiffuser(on); return }
        route == .wifi ? wifi.setDiffuser(on) : ble.setDiffuser(on)
    }
    func setFan(_ on: Bool) {
        if let demo { demo.setFan(on); return }
        route == .wifi ? wifi.setFan(on) : ble.setFan(on)
    }

    var scheduleSource: any ScheduleSource {
        if let demo { return demo }
        return route == .wifi ? wifi : ble
    }

    var isReachable: Bool {
        if isDemo { return true }
        switch route {
        case .wifi:
            return wifi.isOnline
        case .bluetooth:
            if case .connected = ble.connection { return true }
            return false
        }
    }

    /// Details read over Bluetooth are stored on the broker for the bridge, Home Assistant and every other phone. Details read this session always are;
    /// details only remembered from earlier are offered just when the broker has none. (Never in demo mode.)
    private func shareWhatIsKnown() {
        if isDemo { return }
        if let live = ble.status.info { wifi.shareDeviceInfo(live) }
        else if let remembered = DeviceInfoCache.load() { wifi.shareRememberedDeviceInfo(remembered) }
    }

    /// What the diffuser says about itself, for Settings: live from whichever route is in use, filled in from the last time we saw it.
    var deviceInfo: DeviceInfo? {
        if isDemo { return .demo }
        let live = route == .wifi ? wifi.deviceInfo : ble.status.info
        let merged = (DeviceInfoCache.load() ?? DeviceInfo()).merging(live)
        return merged.isEmpty ? nil : merged
    }

    /// What the schedule says about now, for the Control tab: the cycle in effect, or the next one. nil while no schedule is known.
    var cycleSummary: (title: String, detail: String)? { cycleSummary(at: Date()) }

    func cycleSummary(at date: Date) -> (title: String, detail: String)? {
        guard let week = scheduleSource.weekSchedule ?? ScheduleCache.load() else { return nil }
        if status.diffuserOn == false { return ("Off", "The diffuser is switched off") }
        let inEffect = CycleStatus.current(week: week, now: date)
        // The live phase is shown only when the diffuser reports it just now AND the schedule says a window is open; anything else falls back to the schedule.
        let live = liveCycle(at: date)
        if isDemo, let live, let line = live.display(at: date) { return line }          // the demo has no real clock to agree with
        return LiveCycle.headline(live: live, schedule: inEffect, now: date) ?? inEffect.display(today: WeekSchedule.todayIndex(date))
    }

    /// The live spray/rest phase. Wi-Fi only: over Bluetooth the diffuser refuses the status read, so there is none.
    func liveCycle(at date: Date) -> LiveCycle? {
        if isDemo {                                                   // a pretend 15 s spray / 2 min rest
            let t = Int(date.timeIntervalSince1970) % 135
            return t < 15 ? LiveCycle(phase: .spray, left: 15 - t, receivedAt: date) : LiveCycle(phase: .rest, left: 135 - t, receivedAt: date)
        }
        guard route == .wifi else { return nil }
        return wifi.liveCycle(at: date)
    }

    /// Keeps the bridge reading the phase while the Control screen is open on Wi-Fi.
    func keepWatchingCycle() async {
        while !Task.isCancelled {
            if route == .wifi { wifi.watchCycle() }
            try? await Task.sleep(for: .seconds(20))
        }
    }

    /// Today's windows as one line for the Control tab, from the live schedule or the last one seen.
    var todaySummary: String? {
        guard let week = scheduleSource.weekSchedule ?? ScheduleCache.load() else { return nil }
        let plan = DayPlan(week.days[WeekSchedule.todayIndex()])
        guard let first = plan.enabledWindows.first else { return "Off all day" }
        let more = plan.enabledWindows.count > 1 ? " (+\(plan.enabledWindows.count - 1) more)" : ""
        return "\(TimeText.range(first)) · \(TimeText.duration(seconds: first.spraySeconds)) on, \(TimeText.duration(seconds: first.pauseSeconds)) off\(more)"
    }
}
