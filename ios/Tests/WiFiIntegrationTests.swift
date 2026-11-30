import XCTest
@testable import MyDiffuser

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

    /// Reads the week through the bridge, changes ONE slot on ONE day, checks the diffuser stored it and nothing else changed,
    /// then restores it. Needs bridge 0.1.9+ and the explicit opt-in TEST_RUNNER_AROMA_WRITE_TEST=1 (it writes to the real diffuser).
    func testScheduleChangeAndRestoreThroughTheBridge() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AROMA_HOST"], let user = env["AROMA_USER"], let password = env["AROMA_PASSWORD"] else { throw XCTSkip("No broker details.") }
        try XCTSkipUnless(env["AROMA_WRITE_TEST"] == "1", "Writes to the real diffuser; enable with TEST_RUNNER_AROMA_WRITE_TEST=1.")
        let wifi = WiFiController()
        defer { wifi.forgetSettings() }
        wifi.save(host: host, port: "1883", username: user, password: password)

        let arrived = await wait(25) { wifi.weekSchedule != nil }
        XCTAssertTrue(arrived, "the week's schedule never arrived (is the bridge 0.1.9 or newer?)")
        guard arrived, let before = wifi.weekSchedule else { return }

        let dayIndex = 2                                                        // Wednesday
        let mask = WeekSchedule.mask(forDay: dayIndex)
        let original = before.days[dayIndex]
        var changed = original
        changed.slots[0].spraySeconds += original.slots[0].spraySeconds < 300 ? 1 : -1

        wifi.saveSchedule(changed, dayMask: mask)
        let saved = await wait(25) { wifi.scheduleSaveResult == .saved }
        XCTAssertTrue(saved, "the change was not confirmed: \(String(describing: wifi.scheduleSaveResult))")
        let after = wifi.weekSchedule
        XCTAssertEqual(after?.days[dayIndex], changed)
        for other in 0..<WeekSchedule.dayCount where other != dayIndex { XCTAssertEqual(after?.days[other], before.days[other], "day \(other) changed") }

        wifi.saveSchedule(original, dayMask: mask)                              // put it back
        let restored = await wait(25) { wifi.scheduleSaveResult == .saved && wifi.weekSchedule?.days[dayIndex] == original }
        XCTAssertTrue(restored, "the original schedule was not restored")
    }

    /// A card edit that touches SEVERAL days (the biggest card, e.g. Mon, Wed-Sat), saved through the app's real ScheduleController,
    /// WeekPlan and WiFiController. Run in two steps so the result can be checked independently over Bluetooth in between:
    /// TEST_RUNNER_AROMA_STEP=change (spray +1 on the biggest card) then TEST_RUNNER_AROMA_STEP=restore (put it back and compare with the original).
    /// Needs bridge 0.1.9+ and TEST_RUNNER_AROMA_WRITE_TEST=1 (it writes to the real diffuser).
    func testMultiDayCardEditThroughTheApp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AROMA_HOST"], let user = env["AROMA_USER"], let password = env["AROMA_PASSWORD"] else { throw XCTSkip("No broker details.") }
        try XCTSkipUnless(env["AROMA_WRITE_TEST"] == "1", "Writes to the real diffuser; enable with TEST_RUNNER_AROMA_WRITE_TEST=1.")
        let step = env["AROMA_STEP"] ?? "change"
        let wifi = WiFiController()
        defer { wifi.forgetSettings() }
        wifi.save(host: host, port: "1883", username: user, password: password)
        let arrived = await wait(25) { wifi.weekSchedule != nil }
        XCTAssertTrue(arrived, "the week never arrived")
        guard arrived, let current = wifi.weekSchedule else { return }

        var plan = WeekPlan(current)
        guard let biggest = plan.entries.max(by: { $0.days.count < $1.days.count }), biggest.days.count >= 3 else { return XCTFail("no card covers several days") }
        let controller = ScheduleController()
        if step == "change" {
            var edited = biggest
            edited.spraySeconds += edited.spraySeconds < 300 ? 1 : -1
            plan.replace(biggest, with: edited)
            XCTAssertEqual(plan.changes().count, 1, "one write should cover all the days of that card")
            XCTAssertEqual(plan.changes().first?.days, biggest.days)
            await controller.commit(plan, via: wifi)
            XCTAssertEqual(controller.state, .saved, "the app did not confirm the multi-day save")
            let after = WeekPlan(try XCTUnwrap(wifi.weekSchedule))
            let moved = after.entries.first { $0.days == biggest.days }
            XCTAssertEqual(moved?.spraySeconds, edited.spraySeconds, "the whole card should have the new spray time")
            print("AROMA_TEST changed days \(biggest.days.sorted()) spray \(biggest.spraySeconds) -> \(edited.spraySeconds)")
        } else {
            // restore: find the card with those days (its spray is the changed one) and put the original spray back
            var restored = biggest
            restored.spraySeconds += restored.spraySeconds < 300 ? -1 : 1
            // the original was one lower (or higher, if the change step hit the limit); the caller passes it in explicitly to be exact
            if let original = env["AROMA_ORIGINAL_SPRAY"].flatMap(Int.init) { restored.spraySeconds = original }
            plan.replace(biggest, with: restored)
            await controller.commit(plan, via: wifi)
            XCTAssertEqual(controller.state, .saved, "the restore was not confirmed")
            print("AROMA_TEST restored days \(biggest.days.sorted()) spray -> \(restored.spraySeconds)")
        }
    }
}
