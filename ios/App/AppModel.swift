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
    #if DEBUG
    let demo: DemoScheduleSource? = ProcessInfo.processInfo.arguments.contains("-demo") ? DemoScheduleSource() : nil
    #endif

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
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.evaluate()
            }
        }
    }

    // MARK: Choosing a route

    private func evaluate() {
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

    var status: DiffuserStatus { route == .wifi ? wifi.status : ble.status }
    func setDiffuser(_ on: Bool) { route == .wifi ? wifi.setDiffuser(on) : ble.setDiffuser(on) }
    func setFan(_ on: Bool) { route == .wifi ? wifi.setFan(on) : ble.setFan(on) }

    var scheduleSource: any ScheduleSource {
        #if DEBUG
        if let demo { return demo }
        #endif
        return route == .wifi ? wifi : ble
    }

    var isReachable: Bool {
        #if DEBUG
        if demo != nil { return true }
        #endif
        switch route {
        case .wifi:
            return wifi.isOnline
        case .bluetooth:
            if case .connected = ble.connection { return true }
            return false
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
