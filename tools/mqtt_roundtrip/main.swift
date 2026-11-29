// Proves the app's MQTT client against a real broker: connect with the restricted login, find the diffuser from the bridge's
// topics, turn the fan OFF then ON over Wi-Fi, and wait for the bridge to report each change.
// Build: swiftc -swift-version 5 ios/Core/MQTT.swift ios/Core/MQTTClient.swift tools/mqtt_roundtrip/main.swift -o mqtt_roundtrip
// Run:   ./mqtt_roundtrip config.local.env
import Foundation

var env: [String: String] = [:]
for line in (try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))?.split(separator: "\n") ?? [] {
    let t = line.trimmingCharacters(in: .whitespaces)
    if t.isEmpty || t.hasPrefix("#") { continue }
    if let i = t.firstIndex(of: "=") { env[String(t[..<i])] = String(t[t.index(after: i)...]) }
}
setbuf(stdout, nil)

@MainActor func run() {
    let client = MQTTClient(.init(host: env["UPSTREAM_MQTT_HOST"] ?? env["MQTT_HOST"] ?? "", port: 1883,
                                  username: env["MQTT_USER"], password: env["MQTT_PASSWORD"], clientID: "aroma-app-roundtrip"))
    var mac: String?
    var fan: Bool?
    var waiting: Bool?                       // the fan state we are waiting to see
    var step = 0
    func finish(_ ok: Bool, _ text: String) { print(ok ? "PASS: \(text)" : "FAIL: \(text)"); exit(ok ? 0 : 1) }

    client.onState = { print("client state:", $0) }
    client.onMessage = { topic, payload in
        guard let message = AromaTopics.parse(topic: topic, payload: payload) else { return }
        switch message {
        case .availability(let m, let online): mac = m; print("diffuser", m.prefix(4) + "…", online ? "online" : "OFFLINE")
        case .fan(let m, let on):
            mac = m; fan = on; print("fan state:", on ? "ON" : "OFF")
            if on == waiting {
                waiting = nil
                if step == 1 {                              // OFF seen: now turn it back ON
                    step = 2; waiting = true
                    client.publish(AromaTopics.command(mac: m, switchName: "fan"), "ON"); print("-> fan ON")
                } else if step == 2 { finish(true, "fan went OFF and back ON through the app's MQTT client") }
            }
        case .diffuser(_, let on): print("diffuser state:", on ? "ON" : "OFF")
        case .scheduleDay: break
        }
    }
    client.subscribe(AromaTopics.subscriptions)
    client.connect()

    Task { @MainActor in
        try? await Task.sleep(for: .seconds(4))
        guard let m = mac, let current = fan else { finish(false, "did not hear from the diffuser (no state received)"); return }
        guard current else { finish(false, "the fan is already off; not starting"); return }
        step = 1; waiting = false
        client.publish(AromaTopics.command(mac: m, switchName: "fan"), "OFF"); print("-> fan OFF")
        try? await Task.sleep(for: .seconds(25))
        client.publish(AromaTopics.command(mac: m, switchName: "fan"), "ON")          // safety: never leave the fan off
        finish(false, "timed out waiting for the bridge to report the change (sent ON to restore the fan)")
    }
}
Task { @MainActor in run() }
RunLoop.main.run()
