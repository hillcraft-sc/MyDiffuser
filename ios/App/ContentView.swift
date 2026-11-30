import SwiftUI

struct ContentView: View {
    @State private var model = AppModel()
    @State private var tab = Self.launchTab
    @State private var pendingSetup: SetupLink?

    private static var launchTab: Tab {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let t = Tab(rawValue: args[i + 1]) { return t }
        #endif
        return .control
    }

    enum Tab: String { case control, schedule, settings }

    var body: some View {
        TabView(selection: $tab) {
            controlTab.tabItem { Label("Control", systemImage: "switch.2") }.tag(Tab.control)
            ScheduleTab(model: model).tabItem { Label("Schedule", systemImage: "calendar") }.tag(Tab.schedule)
            NavigationStack { WiFiSettingsView(wifi: model.wifi, appearance: Bindable(model).appearance, info: model.deviceInfo) }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
        .preferredColorScheme(model.appearance.colorScheme)
        .tint(Brand.accent)                                                   // buttons, tab selection, sliders and the toggles (which iOS makes green otherwise)
        .onOpenURL { url in
            if let link = SetupLink(url: url) { pendingSetup = link }          // never logged: it may hold the password
        }
        .sheet(item: $pendingSetup) { link in
            SetupLinkSheet(link: link, wifi: model.wifi) { saved in
                pendingSetup = nil
                if saved { tab = .settings }
            }
        }
    }

    private var controlTab: some View {
        NavigationStack {
            List {
                if model.isDemo { demoBanner } else { routeSection }
                if bluetoothBlocksControls { EmptyView() }
                else if model.isReachable { controlsSection }
                else if model.route == .bluetooth { devicesSection }
                if offersDemo { demoOffer }
            }
            .navigationTitle("Diffuser")
            .task { await model.keepWatchingCycle() }                 // while this screen is open on Wi-Fi, keep the live spray/rest phase coming
        }
    }

    /// True when Bluetooth is the route but cannot be used at all (off, denied, or missing). The demo bypasses this: it uses no Bluetooth.
    private var bluetoothBlocksControls: Bool {
        if model.isDemo { return false }
        if model.route == .bluetooth, case .bluetoothUnavailable = model.ble.connection { return true }
        return false
    }

    // MARK: The demo

    /// Offered only while the app has nothing real to show: no Wi-Fi setup and no diffuser connected.
    private var offersDemo: Bool { !model.isDemo && !model.wifi.isConfigured && !model.isReachable }

    private var demoOffer: some View {
        Section {
            Button { model.startDemo() } label: { Label("Try the demo", systemImage: "play.circle") }
        } footer: {
            Text("No diffuser? Look around with a pretend one: the switches, the schedule and the spray cycle all work. Nothing is sent to any device or server, and nothing is saved.")
        }
    }

    private var demoBanner: some View {
        Section {
            Label("Demo: a pretend diffuser", systemImage: "play.circle.fill").foregroundStyle(Brand.accent)
            Button("Leave the demo", role: .destructive) { model.endDemo() }
        } footer: {
            Text("Nothing here is real. Nothing is sent to any device or server, and nothing is saved.")
        }
    }

    // MARK: Connection

    private var routeSection: some View {
        Section {
            Picker("Connect using", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
                ForEach(AppModel.Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            routeStatus
            if let notice = model.ble.notice, model.route == .bluetooth { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            if model.mode == .automatic { Text("Auto uses Wi-Fi when it works and falls back to Bluetooth.") }
        }
    }

    @ViewBuilder private var routeStatus: some View {
        switch model.route {
        case .wifi:
            switch model.wifi.connection {
            case .notConfigured: Button { tab = .settings } label: { Label("Set up Wi-Fi control", systemImage: "wifi") }
            case .connecting: Label("Connecting over Wi-Fi…", systemImage: "arrow.triangle.2.circlepath")
            case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .needsTrust: Button { tab = .settings } label: { Label("Confirm the broker's certificate", systemImage: "lock.trianglebadge.exclamationmark") }
            case .connected:
                if model.wifi.isOnline { Label("Connected over Wi-Fi", systemImage: "wifi").foregroundStyle(Brand.accent) }
                else { Label(model.wifi.hasDevice ? "The diffuser is offline on Wi-Fi" : "Waiting for the diffuser…", systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
            }
        case .bluetooth:
            switch model.ble.connection {
            case .bluetoothUnavailable(let message): Label(message, systemImage: "exclamationmark.triangle")
            case .idle, .scanning: Label("Looking for your diffuser over Bluetooth…", systemImage: "dot.radiowaves.left.and.right")
            case .connecting(let name): Label("Connecting to \(name)…", systemImage: "arrow.triangle.2.circlepath")
            case .connected(let name):
                Label("Connected to \(name) over Bluetooth", systemImage: "checkmark.circle.fill").foregroundStyle(Brand.accent)
                if let signal = model.ble.signal { signalRow(signal) }
            }
            if model.mode == .automatic && !model.wifi.isConfigured {
                Button { tab = .settings } label: { Label("Set up Wi-Fi control", systemImage: "wifi") }
            }
        }
    }

    private func signalRow(_ dBm: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Signal")
                Spacer()
                Text("\(dBm) dBm").foregroundStyle(.secondary)
            }
            if dBm < -85 {
                Text("Weak signal. Commands may be slow or fail; try moving closer to the diffuser.")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    // MARK: Bluetooth device list

    private var devicesSection: some View {
        Section("Diffusers nearby") {
            if model.ble.found.isEmpty {
                Text("None found yet. Stand near the diffuser and make sure no other app is connected to it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(model.ble.found) { device in
                Button { model.ble.connect(to: device.id) } label: {
                    HStack { Text(device.name); Spacer(); Text("\(device.rssi) dBm").foregroundStyle(.secondary) }
                }
            }
        }
    }

    // MARK: Controls

    private var controlsSection: some View {
        Group {
            Section("Controls") {
                switchRow("Diffuser", systemImage: "drop.fill", known: model.status.diffuserOn != nil,
                          isOn: Binding(get: { model.status.diffuserOn ?? false }, set: { model.setDiffuser($0) }))
                switchRow("Fan", systemImage: "fan.fill", known: model.status.fanOn != nil,
                          isOn: Binding(get: { model.status.fanOn ?? false }, set: { model.setFan($0) }))
            }
            if let cycle = model.cycleSummary {
                Section {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let line = model.cycleSummary(at: context.date) ?? cycle
                        HStack(alignment: .firstTextBaseline) {
                            Label(line.title, systemImage: line.title == "Spraying" ? "drop.fill" : "drop.circle")
                                .foregroundStyle(["Now", "Spraying"].contains(line.title) ? Brand.accent : .primary)
                            Spacer()
                            Text(line.detail).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            if let today = model.todaySummary {
                Section {
                    Button { tab = .schedule } label: {
                        HStack { Label("Today", systemImage: "calendar"); Spacer(); Text(today).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                    }
                    .buttonStyle(.plain)
                } footer: { Text("Tap to open the schedule.") }
            }
            if model.route == .bluetooth && !model.isDemo {
                Section {
                    Button("Refresh", action: model.ble.refresh)
                    Button("Disconnect", role: .destructive, action: model.ble.disconnect)
                }
            }
        }
    }

    /// The binding reads the live value from the model. (A binding that returns a value captured when the
    /// screen was drawn makes the switch snap back to the old position for a moment after each tap.)
    private func switchRow(_ title: String, systemImage: String, known: Bool, isOn: Binding<Bool>) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if known {
                Toggle(title, isOn: isOn).labelsHidden()
            } else {
                ProgressView()
            }
        }
    }
}
