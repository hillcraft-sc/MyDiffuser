import SwiftUI

struct ContentView: View {
    @State private var controller = DiffuserController()

    var body: some View {
        NavigationStack {
            List {
                statusSection
                switch controller.connection {
                case .connected: controlsSection
                case .bluetoothUnavailable: EmptyView()
                default: devicesSection
                }
            }
            .navigationTitle("Diffuser")
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section {
            switch controller.connection {
            case .bluetoothUnavailable(let message):
                Label(message, systemImage: "exclamationmark.triangle")
            case .idle, .scanning:
                Label("Looking for your diffuser…", systemImage: "dot.radiowaves.left.and.right")
            case .connecting(let name):
                Label("Connecting to \(name)…", systemImage: "arrow.triangle.2.circlepath")
            case .connected(let name):
                Label("Connected to \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if let signal = controller.signal { signalRow(signal) }
            }
            if let notice = controller.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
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

    private var devicesSection: some View {
        Section("Diffusers nearby") {
            if controller.found.isEmpty {
                Text("None found yet. Stand near the diffuser and make sure no other app is connected to it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(controller.found) { device in
                Button { controller.connect(to: device.id) } label: {
                    HStack { Text(device.name); Spacer(); Text("\(device.rssi) dBm").foregroundStyle(.secondary) }
                }
            }
        }
    }

    private var controlsSection: some View {
        Group {
            Section("Controls") {
                switchRow("Diffuser", systemImage: "drop.fill", known: controller.status.diffuserOn != nil,
                          isOn: Binding(get: { controller.status.diffuserOn ?? false }, set: { controller.setDiffuser($0) }))
                switchRow("Fan", systemImage: "fan.fill", known: controller.status.fanOn != nil,
                          isOn: Binding(get: { controller.status.fanOn ?? false }, set: { controller.setFan($0) }))
            }
            Section("Cycle") {
                row("Spray time", seconds: controller.status.workSeconds)
                row("Pause time", seconds: controller.status.pauseSeconds)
                Text("Editing the schedule is not available yet.").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("Refresh", action: controller.refresh)
                Button("Disconnect", role: .destructive, action: controller.disconnect)
            }
        }
    }

    /// The binding reads the live value from the controller. (A binding that returns a value captured when the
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

    private func row(_ title: String, seconds: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(seconds.map { "\($0) s" } ?? "…").foregroundStyle(.secondary)
        }
    }
}
