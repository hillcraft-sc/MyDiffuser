import SwiftUI

/// Shown when the app is opened from a setup link: lists exactly what the link would set and applies it only when you confirm.
struct SetupLinkSheet: View {
    let link: SetupLink
    let wifi: WiFiController
    let onFinish: (_ saved: Bool) -> Void
    @State private var password: String

    init(link: SetupLink, wifi: WiFiController, onFinish: @escaping (Bool) -> Void) {
        self.link = link; self.wifi = wifi; self.onFinish = onFinish
        _password = State(initialValue: link.password ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("Broker", link.host)
                    row("Port", String(link.port))
                    row("Encryption", link.useTLS ? "On" : "Off")
                    row("Username", link.username)
                    if let pin = link.pinnedFingerprint {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Trusted certificate").foregroundStyle(.secondary)
                            Text(pin).font(.system(.footnote, design: .monospaced))
                        }
                    }
                } header: { Text("This link sets") } footer: {
                    Text("Only continue if you trust whoever sent this and it is your own broker. These settings decide where the app sends your broker password.")
                }

                Section {
                    SecureField("Password", text: $password)
                } header: { Text("Password") } footer: {
                    Text(link.password == nil ? "The link does not include the password. Enter the one for this broker." : "The link included the password.")
                }

                if wifi.isConfigured, wifi.host != link.host {
                    Section { Label("This replaces the broker you have set up now (\(wifi.host)).", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }

                Section {
                    Button("Save and connect") { wifi.apply(link, password: password); onFinish(true) }
                        .disabled(password.isEmpty)
                }
            }
            .navigationTitle("Set up with these settings?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onFinish(false) } } }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).textSelection(.enabled) }
    }
}
