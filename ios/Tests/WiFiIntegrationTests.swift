import XCTest
@testable import AromaClone

/// Runs the app's real Wi-Fi controller (settings, Keychain, MQTT client) against a real broker and a real diffuser.
/// Skipped unless the broker details are supplied through the environment (TEST_RUNNER_AROMA_HOST / _USER / _PASSWORD).
@MainActor
final class WiFiIntegrationTests: XCTestCase {
    private func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; try? await Task.sleep(for: .milliseconds(250)) }
        return condition()
    }

    func testFanTogglesThroughTheBroker() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AROMA_HOST"], let user = env["AROMA_USER"], let password = env["AROMA_PASSWORD"] else {
            throw XCTSkip("No broker details in the environment; skipping the live test.")
        }
        let wifi = WiFiController()
        defer { wifi.forgetSettings() }                                       // leave no settings or Keychain entry behind
        wifi.save(host: host, port: "1883", username: user, password: password)

        let came = await wait(15) { wifi.isOnline && wifi.status.fanOn != nil }
        XCTAssertTrue(came, "the diffuser did not appear as online through the broker")
        guard came, let mac = wifi.selectedMAC else { return }
        XCTAssertTrue(wifi.isConfigured)
        try XCTSkipUnless(wifi.status.fanOn == true, "the fan is not on; not changing it")

        func received() -> Bool? { wifi.devices[mac]?.fanOn }                   // what the broker last reported, not what was tapped
        wifi.setFan(false)
        XCTAssertEqual(wifi.status.fanOn, false, "the switch should show the tapped value immediately")
        let wentOff = await wait(15) { received() == false }
        XCTAssertTrue(wentOff, "the bridge never reported the fan turning off")

        wifi.setFan(true)
        let wentOn = await wait(15) { received() == true }
        XCTAssertTrue(wentOn, "the bridge never reported the fan turning back on")
        XCTAssertEqual(wifi.status.fanOn, true)
    }

    func testRefusedLoginIsReported() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AROMA_HOST"] else { throw XCTSkip("No broker details in the environment.") }
        let wifi = WiFiController()
        defer { wifi.forgetSettings() }
        wifi.save(host: host, port: "1883", username: "not-a-user", password: "wrong-password")
        let failed = await wait(10) { if case .failed = wifi.connection { true } else { false } }
        XCTAssertTrue(failed, "a wrong login should show as a failed connection")
        XCTAssertFalse(wifi.isOnline)
    }
}
