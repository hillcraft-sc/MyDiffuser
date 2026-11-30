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
    @State private var useTLS = false
    @State private var loaded = false
    @State private var includePassword = false

    var body: some View {
        Form {
            if case .needsTrust(let fingerprint) = wifi.connection { trustSection(fingerprint) }       // first, so it cannot be missed

            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppModel.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: { Text("Appearance") } footer: { Text("System follows your iPhone's Light or Dark setting.") }

            Section {
                TextField("Broker address (for example homeassistant.local)", text: $host)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Toggle("Encrypt the connection (TLS)", isOn: $useTLS)
                TextField("Port", text: $port).keyboardType(.numberPad)
                TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(wifi.hasPassword ? "Password (saved; leave empty to keep)" : "Password", text: $password)
            } header: {
                Text("MQTT broker")
            } footer: {
                Text(useTLS
                     ? "This is the broker your Home Assistant uses. Use a login that can only reach the diffuser's topics. The connection is encrypted (usually port 8883). A certificate your phone does not recognize, such as one you made yourself, is shown once so you can confirm it."
                     : "This is the broker your Home Assistant uses. Use a login that can only reach the diffuser's topics. The connection is not encrypted, so use it only on your home network and never expose the broker to the internet.")
            }

            Section("Status") { statusRow }

            if let link = wifi.setupLink(includePassword: includePassword) { shareSection(link) }

            if useTLS, let pinned = wifi.pinnedFingerprint {
                Section {
                    Text(pinned).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Button("Forget this certificate") { wifi.forgetTrustedCertificate() }
                } header: { Text("Trusted certificate") } footer: {
                    Text("The app connects only to a broker that presents exactly this certificate.")
                }
            }

            if wifi.deviceList.count > 1 {
                Section("Diffuser") {
                    Picker("Diffuser", selection: Binding(get: { wifi.selectedMAC ?? "" }, set: { wifi.selectedMAC = $0 })) {
                        ForEach(wifi.deviceList, id: \.self) { Text($0).tag($0) }
                    }
                }
            }

            Section {
                Button("Save and connect") {
                    wifi.save(host: host, port: port, username: username, password: password, useTLS: useTLS)
                    password = ""
                }
                .disabled(host.isEmpty || username.isEmpty || (password.isEmpty && !wifi.hasPassword))
                if wifi.isConfigured {
                    Button("Remove Wi-Fi settings", role: .destructive) { wifi.forgetSettings(); host = ""; username = ""; port = "1883"; useTLS = false }
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { host = wifi.host; port = wifi.port; username = wifi.username; useTLS = wifi.useTLS; loaded = true }
        .onChange(of: useTLS) { _, on in                      // switching encryption on or off moves the standard port with it
            guard loaded else { return }
            if on, port == "1883" { port = "8883" } else if !on, port == "8883" { port = "1883" }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch wifi.connection {
        case .notConfigured: Label("Not set up", systemImage: "wifi.slash").foregroundStyle(.secondary)
        case .connecting: Label("Connecting to the broker…", systemImage: "arrow.triangle.2.circlepath")
        case .connected:
            Label("Connected to the broker", systemImage: "checkmark.circle.fill").foregroundStyle(Brand.accent)
            Text(wifi.hasDevice ? (wifi.isOnline ? "The diffuser is online." : "The diffuser is offline.") : "Waiting for the diffuser to appear…")
                .font(.footnote).foregroundStyle(.secondary)
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .needsTrust: Label("Waiting for you to confirm the certificate (at the top)", systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
        }
    }

    /// A QR code and link for setting up another phone with these broker settings.
    private func shareSection(_ link: SetupLink) -> some View {
        Section {
            Toggle("Include the password", isOn: $includePassword)
            if includePassword {
                Label("Anyone who scans this code or gets this link gets the password. Share it only with people in your home, and do not post a screenshot.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if let image = QRCode.image(for: link.url.absoluteString) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 240).frame(maxWidth: .infinity)
                    .accessibilityLabel("QR code with the broker settings")
            }
            ShareLink(item: link.url) { Label("Share link", systemImage: "square.and.arrow.up") }
        } header: { Text("Set up another phone") } footer: {
            Text("On the other iPhone, point the Camera at this code and tap the banner. It opens this app with these settings for you to confirm."
                 + (includePassword ? "" : " The password is not included: they enter it themselves."))
        }
    }

    private func trustSection(_ fingerprint: String) -> some View {
        Section {
            Label("Confirm this certificate", systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
            Text(fingerprint).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            Button("Trust this certificate and connect") { wifi.trust(fingerprint: fingerprint) }
        } footer: {
            Text("Your phone does not recognize the broker's certificate. If you made it yourself with tools/make-broker-cert.sh, trust it only if this fingerprint is exactly what the script printed. Otherwise do not connect.")
        }
    }
}
