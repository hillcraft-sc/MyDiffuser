import Foundation
import Observation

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

    let ble = DiffuserController()
    let wifi = WiFiController()

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "route.mode"); evaluate() }
    }
    private(set) var route: Route = .bluetooth

    @ObservationIgnored private var unreachableSince: Date?
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "route.mode") ?? "") ?? .automatic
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
        if desired != route { route = desired; applyRoute() }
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

    var scheduleSource: any ScheduleSource { route == .wifi ? wifi : ble }

    var isReachable: Bool {
        switch route {
        case .wifi: wifi.isOnline
        case .bluetooth: if case .connected = ble.connection { true } else { false }
        }
    }
}
