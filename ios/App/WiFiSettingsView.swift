import SwiftUI

/// Where your MQTT broker is, and the (restricted) login the app should use. The password is kept in the iPhone's Keychain.
struct WiFiSettingsView: View {
    let wifi: WiFiController
    @Binding var appearance: AppModel.Appearance
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var port = "1883"
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppModel.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: { Text("Appearance") } footer: { Text("System follows your iPhone's Light or Dark setting.") }

            Section {
                TextField("Broker address (for example homeassistant.local)", text: $host)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Port", text: $port).keyboardType(.numberPad)
                TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(wifi.hasPassword ? "Password (saved; leave empty to keep)" : "Password", text: $password)
            } header: {
                Text("MQTT broker")
            } footer: {
                Text("This is the broker your Home Assistant uses. Use a login that can only reach the diffuser's topics. The connection is not encrypted, so use it only on your home network and never expose the broker to the internet.")
            }

            Section("Status") { statusRow }

            if wifi.deviceList.count > 1 {
                Section("Diffuser") {
                    Picker("Diffuser", selection: Binding(get: { wifi.selectedMAC ?? "" }, set: { wifi.selectedMAC = $0 })) {
                        ForEach(wifi.deviceList, id: \.self) { Text($0).tag($0) }
                    }
                }
            }

            Section {
                Button("Save and connect") {
                    wifi.save(host: host, port: port, username: username, password: password)
                    password = ""
                }
                .disabled(host.isEmpty || username.isEmpty || (password.isEmpty && !wifi.hasPassword))
                if wifi.isConfigured {
                    Button("Remove Wi-Fi settings", role: .destructive) { wifi.forgetSettings(); host = ""; username = ""; port = "1883" }
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { host = wifi.host; port = wifi.port; username = wifi.username }
    }

    @ViewBuilder private var statusRow: some View {
        switch wifi.connection {
        case .notConfigured: Label("Not set up", systemImage: "wifi.slash").foregroundStyle(.secondary)
        case .connecting: Label("Connecting to the broker…", systemImage: "arrow.triangle.2.circlepath")
        case .connected:
            Label("Connected to the broker", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Text(wifi.hasDevice ? (wifi.isOnline ? "The diffuser is online." : "The diffuser is offline.") : "Waiting for the diffuser to appear…")
                .font(.footnote).foregroundStyle(.secondary)
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}
