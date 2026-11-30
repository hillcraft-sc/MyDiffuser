import CoreImage
import XCTest

/// Taps through the schedule screens the way a person would, and checks nothing disappears and the app never resets.
/// Demo mode needs nothing. Live mode (TEST_RUNNER_AROMA_DEBUG_FILE = a private file with the broker details) runs against a real broker and
/// diffuser, and only ever looks and cancels: it never saves anything to the diffuser.
final class ScheduleUITests: XCTestCase {
    private var app: XCUIApplication!
    private var shots: String { ProcessInfo.processInfo.environment["SHOT_DIR"] ?? NSTemporaryDirectory() }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func launch(live: Bool, refreshing: Bool = false, extra: [String] = []) {
        var args = ["-tab", "schedule"] + extra
        if refreshing { args.append("-demoRefresh") }
        if live, let file = ProcessInfo.processInfo.environment["AROMA_DEBUG_FILE"] { args += ["-debugBrokerFile", file] } else { args.append("-demo") }
        app.launchArguments = args
        app.launch()
    }

    private func snap(_ name: String) {
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots + "/\(name).png"))
    }

    private var cardSwitches: XCUIElementQuery { app.switches.matching(NSPredicate(format: "label == 'On'")) }
    private var cardCount: Int { cardSwitches.count }

    private func assertAlive(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.state, .runningForeground, "the app is no longer running after: \(step)", file: file, line: line)
        snap("after-" + step.replacingOccurrences(of: " ", with: "-"))
    }

    private func openFirstCard() {
        let card = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'spray'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "no schedule cards showed")
        card.tap()
        XCTAssertTrue(app.navigationBars["Edit schedule"].waitForExistence(timeout: 6), "the editor did not open")
    }

    private func runTapping(live: Bool) {
        launch(live: live)
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 20), "the Schedule tab never showed")
        let cardsAtStart = cardCount
        XCTAssertGreaterThan(cardsAtStart, 0, "there should be at least one schedule card")
        snap("list")

        // open a schedule, tap around in it, and cancel: nothing may disappear or change
        openFirstCard()
        snap("editor")
        app.staticTexts["From"].tap();                                   assertAlive("tap the From label")
        app.staticTexts["Until"].tap();                                  assertAlive("tap the Until label")
        app.staticTexts["Spray for"].tap();                              assertAlive("tap the Spray label")
        app.staticTexts["Then rest for"].tap();                          assertAlive("tap the Rest label")
        app.buttons["Monday"].tap();                                     assertAlive("tap a day circle")
        app.buttons["Monday"].tap();                                     assertAlive("tap it again")
        app.buttons["Weekdays"].tap();                                   assertAlive("tap Weekdays")
        app.buttons["Every day"].tap();                                  assertAlive("tap Every day")
        app.buttons["Increment"].firstMatch.tap();                       assertAlive("spray plus")
        app.buttons["Decrement"].firstMatch.tap();                       assertAlive("spray minus")
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.4);  assertAlive("move the spray slider")
        app.switches["This schedule is on"].tap();                       assertAlive("switch it off")
        app.switches["This schedule is on"].tap();                       assertAlive("switch it on")
        sleep(20);                                                       assertAlive("wait 20 seconds with edits in progress")
        XCTAssertTrue(app.navigationBars["Edit schedule"].exists, "the editor closed by itself")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 5), "did not return to the list")
        XCTAssertEqual(cardCount, cardsAtStart, "cancelling changed the number of schedules")
        assertAlive("cancel")

        // the new-schedule sheet opens, can be filled in, and cancels cleanly
        app.buttons["Add a schedule"].tap()
        XCTAssertTrue(app.navigationBars["New schedule"].waitForExistence(timeout: 6), "the new schedule sheet did not open")
        app.buttons["Weekends"].tap();                                   assertAlive("pick weekends")
        app.buttons["Cancel"].tap()
        XCTAssertEqual(cardCount, cardsAtStart, "cancelling a new schedule added one")
    }

    func testTappingAroundInDemoMode() { runTapping(live: false) }

    func testTappingAroundAgainstTheRealBroker() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AROMA_DEBUG_FILE"] != nil, "no broker details supplied")
        runTapping(live: true)
    }

    /// Demo mode only (its save is simulated): add, edit, switch off and delete a schedule, checking the list after each.
    func testAddEditAndDeleteInDemoMode() {
        launch(live: false)
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let start = cardCount

        XCTAssertTrue(app.buttons["Add a schedule"].waitForExistence(timeout: 5), "the + button is missing")
        app.buttons["Add a schedule"].tap()
        let opened = app.navigationBars["New schedule"].waitForExistence(timeout: 6)
        snap("after-plus-tap"); try? app.debugDescription.write(toFile: shots + "/tree-plus.txt", atomically: true, encoding: .utf8)
        XCTAssertTrue(opened, "the new schedule sheet did not open")
        // The suggested defaults start in a free time, so a new schedule can be saved straight away (overlaps are refused: see the unit tests)
        XCTAssertTrue(app.buttons["Save"].isEnabled, "a valid schedule should be saveable")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 6))
        let deadline = Date().addingTimeInterval(8)
        while cardCount != start + 1 && Date() < deadline { usleep(200_000) }
        XCTAssertEqual(cardCount, start + 1, "the new schedule did not appear")
        snap("added")

        // switching a card off keeps it in the list
        cardSwitches.firstMatch.tap()
        sleep(2)
        XCTAssertEqual(cardCount, start + 1, "switching a schedule off removed it")
        XCTAssertEqual(app.state, .runningForeground)

        // delete by swiping
        let card = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'spray'")).firstMatch
        card.swipeLeft()
        app.buttons["Delete"].tap()
        let gone = Date().addingTimeInterval(8)
        while cardCount != start && Date() < gone { usleep(200_000) }
        XCTAssertEqual(cardCount, start, "the swiped schedule was not deleted")
        snap("deleted")
    }

    /// Regression test for a bug found on a real phone: while the connection refreshed in the background, editing an existing schedule
    /// was refused as "overlapping another schedule" (it was being compared with its own previous copy).
    func testEditingAScheduleWhileTheScreenKeepsRefreshing() {
        launch(live: false, refreshing: true, extra: ["-editFirst"])          // the editor is open from the start, as when you tap a card
        XCTAssertTrue(app.navigationBars["Edit schedule"].waitForExistence(timeout: 10), "the editor did not open")
        sleep(4)                                                         // several background refreshes while the editor is open
        app.buttons["Increment"].firstMatch.tap()                        // a real change: spray + 1 s
        app.swipeUp(); app.swipeUp()                                     // any warning sits near the bottom of the form
        snap("edit-after-refreshes-bottom")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'overlaps'")).firstMatch.exists,
                       "editing a schedule must never be reported as overlapping itself")
        XCTAssertTrue(app.buttons["Save"].isEnabled, "a valid edit to an existing schedule must be saveable")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 6))
        sleep(3)
        XCTAssertEqual(cardCount, 3, "saving an edit must not duplicate the schedule: the demo week has exactly three")
    }

    // MARK: Encrypted broker connection

    /// Needs a local TLS stand-in broker (tools/mqtt_tls_standin.py with a certificate from tools/make-broker-cert.sh) and a private debug file
    /// (TEST_RUNNER_AROMA_TLS_DEBUG_FILE) holding {"host", "port", "tls": "true", "user", "password"} for it, and TEST_RUNNER_AROMA_TLS_FINGERPRINT.
    func testTrustingAnUnknownCertificateThroughTheSettingsScreen() throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["AROMA_TLS_DEBUG_FILE"], let fingerprint = env["AROMA_TLS_FINGERPRINT"] else {
            throw XCTSkip("No TLS stand-in broker in the environment; skipping.")
        }
        app.launchArguments = ["-tab", "settings", "-resetWiFiSettings", "-debugBrokerFile", file]
        app.launch()
        XCTAssertTrue(app.staticTexts["Confirm this certificate"].waitForExistence(timeout: 15), "an unknown certificate should ask to be confirmed")
        XCTAssertTrue(app.staticTexts[fingerprint].exists, "the fingerprint shown must be the certificate's real one")
        snap("tls-needs-trust")
        app.buttons["Trust this certificate and connect"].tap()
        XCTAssertTrue(app.staticTexts["Connected to the broker"].waitForExistence(timeout: 15), "after trusting it the app should connect")
        let forget = app.buttons["Forget this certificate"]
        for _ in 0..<4 where !forget.exists { app.swipeUp() }           // the trusted certificate is listed further down the screen
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "the trusted certificate should be listed")
        snap("tls-connected")

        forget.tap()                                                    // forgetting it must put the question back
        XCTAssertTrue(app.staticTexts["Confirm this certificate"].waitForExistence(timeout: 15), "after forgetting, the certificate must need confirming again")
        let remove = app.buttons["Remove Wi-Fi settings"]               // leave the simulator as we found it
        for _ in 0..<5 where !remove.isHittable { app.swipeUp() }
        remove.tap()
    }

    // MARK: Appearance

    /// Average brightness (0 dark ... 1 light) of a strip of plain background near the middle of the screen.
    private func screenBrightness() -> Double {
        guard let image = app.screenshot().image.cgImage else { return -1 }
        let w = image.width, h = image.height
        let strip = image.cropping(to: CGRect(x: 0, y: h * 3 / 4, width: w, height: h / 20)) ?? image
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.interpolationQuality = .medium
        ctx.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / (3 * 255)
    }

    private func chooseAppearance(_ name: String) {
        let button = app.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(name) choice in Settings")
        button.tap()
        sleep(1)
    }

    /// The choice must win over the phone's own setting, in the tabs and in the editor sheet, and it must survive a relaunch.
    func testAppearanceChoiceOverridesTheSystemAndIsRemembered() {
        launch(live: false, extra: [])
        app.tabBars.buttons["Settings"].tap()
        chooseAppearance("Light"); snap("appearance-light")
        XCTAssertGreaterThan(screenBrightness(), 0.6, "Light should give a light screen whatever the phone is set to")
        chooseAppearance("Dark"); snap("appearance-dark")
        XCTAssertLessThan(screenBrightness(), 0.3, "Dark should give a dark screen whatever the phone is set to")

        app.tabBars.buttons["Schedule"].tap()
        openFirstCard(); sleep(1); snap("appearance-dark-editor")
        XCTAssertLessThan(screenBrightness(), 0.3, "the schedule editor sheet must follow the choice too")
        app.buttons["Cancel"].tap()

        app.terminate(); launch(live: false, extra: [])
        app.tabBars.buttons["Settings"].tap(); sleep(1)
        XCTAssertLessThan(screenBrightness(), 0.3, "the choice should still be Dark after relaunching")

        chooseAppearance("System")                                        // leave the simulator as we found it
    }

    // MARK: Cycle in effect, and sharing the setup

    func testTheControlScreenShowsTheCycleInEffectOrTheNextOne() {
        app.launchArguments = ["-demo", "-tab", "control"]
        app.launch()
        let line = app.staticTexts.matching(NSPredicate(format: "label == 'Spraying' OR label == 'Resting' OR label == 'Now' OR label == 'Next'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15), "the Control screen should say what the schedule does now or next")
        snap("control-cycle")
    }

    private func writeDebugBroker(_ json: [String: String]) throws -> String {
        let path = NSTemporaryDirectory() + "setup-ui-test-\(UUID().uuidString.prefix(6)).json"
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: path))
        return path
    }

    /// Reads the QR code on the current screen and returns the link it holds.
    private func linkInTheScreenshot() -> SetupLinkProbe? {
        guard let image = CIImage(image: app.screenshot().image),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]),
              let text = (detector.features(in: image).first as? CIQRCodeFeature)?.messageString,
              let comps = URLComponents(string: text), comps.scheme == "mydiffuser", comps.host == "setup" else { return nil }
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        return SetupLinkProbe(items: items)
    }
    struct SetupLinkProbe { let items: [String: String] }

    func testTheShareCodeHoldsThePasswordOnlyWhenAsked() throws {
        let file = try writeDebugBroker(["host": "127.0.0.1", "user": "diffuser", "password": "s3cret&pw"])
        app.launchArguments = ["-tab", "settings", "-resetWiFiSettings", "-debugBrokerFile", file]
        app.launch()
        let qr = app.images["QR code with the broker settings"]
        for _ in 0..<5 where !qr.exists { app.swipeUp() }
        let found = qr.waitForExistence(timeout: 10)
        if !found { snap("share-missing"); try? app.debugDescription.write(toFile: shots + "/share-tree.txt", atomically: true, encoding: .utf8) }
        XCTAssertTrue(found, "a configured phone should offer a QR code for setting up another one")
        let shareLink = app.descendants(matching: .any)["Share link"]
        for _ in 0..<3 where !shareLink.exists { app.swipeUp() }
        XCTAssertTrue(shareLink.waitForExistence(timeout: 5), "there should be a way to send the link as well as the code")

        guard let plain = linkInTheScreenshot() else { return XCTFail("could not read the QR code") }
        XCTAssertEqual(plain.items["host"], "127.0.0.1"); XCTAssertEqual(plain.items["user"], "diffuser"); XCTAssertEqual(plain.items["tls"], "0")
        XCTAssertNil(plain.items["pw"], "the password must not be in the code unless the switch is on")
        snap("share-no-password")

        let toggle = app.switches["Include the password"]
        for _ in 0..<5 where !toggle.isHittable { app.swipeDown() }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()        // the knob is at the right end of the row
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Anyone who scans'")).firstMatch.waitForExistence(timeout: 5), "turning it on should warn")
        for _ in 0..<5 where !qr.isHittable { app.swipeUp() }
        sleep(1)
        guard let withPassword = linkInTheScreenshot() else { return XCTFail("could not read the QR code with the password on") }
        XCTAssertEqual(withPassword.items["pw"]?.removingPercentEncoding, "s3cret&pw", "the password, including its odd characters, must survive the code")
        snap("share-with-password")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()        // leave things tidy
    }

    func testOpeningASetupLinkAsksBeforeChangingAnything() throws {
        app.launchArguments = ["-demo", "-resetWiFiSettings"]
        app.launch()
        app.open(URL(string: "mydiffuser://setup?v=1&host=mqtt.example.com&port=8883&tls=1&user=diffuser")!)
        XCTAssertTrue(app.navigationBars["Set up with these settings?"].waitForExistence(timeout: 10), "a setup link should open a confirmation, not apply silently")
        XCTAssertTrue(app.staticTexts["mqtt.example.com"].exists, "it must show the broker the link points at")
        snap("setup-link-sheet")
        let save = app.buttons["Save and connect"]
        XCTAssertFalse(save.isEnabled, "a link without a password must not be saveable until one is entered")
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText("pw")
        XCTAssertTrue(save.isEnabled, "once a password is entered it can be saved")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Set up with these settings?"].waitForNonExistence(timeout: 5), "Cancel should close it")
    }

    func testABrokenSetupLinkIsIgnored() {
        app.launchArguments = ["-demo", "-resetWiFiSettings"]
        app.launch()
        app.open(URL(string: "mydiffuser://setup?v=1&host=evil.example%2F%40good.example&tls=0&user=u")!)
        XCTAssertFalse(app.navigationBars["Set up with these settings?"].waitForExistence(timeout: 3), "a link with a tricky address must be ignored")
    }

    // MARK: Rotation

    /// A tab, whether the system draws it in a bottom bar (iPhone) or a top bar (iPad).
    private func tab(_ name: String) -> XCUIElement {
        let inBar = app.tabBars.buttons[name]
        return inBar.exists ? inBar : app.buttons[name].firstMatch
    }

    private func snapScreen(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots + "/\(name).png"))
    }

    /// The app supports landscape (and all four orientations on iPad). Rotating must really re-lay the screen out: the window turns wide, the
    /// content stays inside it, and nothing is lost. (Checked by measuring, because screenshots of a rotated simulator are not reliable.)
    func testRotatingToLandscapeAndBackRelaysTheScreens() {
        launch(live: false)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'spray'")).firstMatch.waitForExistence(timeout: 20), "no schedule cards showed")
        let before = cardCount
        XCTAssertGreaterThan(before, 0)
        let portrait = app.windows.firstMatch.frame
        XCTAssertGreaterThan(portrait.height, portrait.width, "starts in portrait")

        for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(window.width, window.height, "the window must turn wide in landscape (\(orientation.rawValue))")
            snapScreen("landscape-\(orientation.rawValue)-schedule")
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertEqual(cardCount, before, "the schedule cards must still be there in landscape")
            let firstCard = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'spray'")).firstMatch.frame
            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(firstCard.insetBy(dx: 1, dy: 1)), "a card must sit inside the window, not off its edge: \(firstCard) vs \(window)")

            tab("Control").tap(); sleep(1); snapScreen("landscape-\(orientation.rawValue)-control")
            XCTAssertTrue(app.staticTexts["Diffuser"].exists || app.navigationBars["Diffuser"].exists, "the Control screen must show in landscape")
            tab("Settings").tap(); sleep(1); snapScreen("landscape-\(orientation.rawValue)-settings")
            XCTAssertTrue(app.staticTexts["Appearance"].exists, "the Settings screen must show in landscape")
            tab("Schedule").tap(); sleep(1)
            XCTAssertEqual(cardCount, before)
        }

        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        let back = app.windows.firstMatch.frame
        XCTAssertGreaterThan(back.height, back.width, "back to portrait")
        XCTAssertEqual(cardCount, before, "and the cards are still there after rotating back")
    }

    // MARK: About this diffuser

    /// The details the diffuser reports show in Settings, with the serial number and address hidden until tapped.
    func testSettingsShowsWhatTheDiffuserReportsWithSecretsHidden() {
        app.launchArguments = ["-demo", "-tab", "settings"]
        app.launch()
        let model = app.staticTexts["A6/Pro300_2_SEG"]
        for _ in 0..<6 where !model.exists { app.swipeUp() }
        XCTAssertTrue(model.waitForExistence(timeout: 10), "the model should show in Settings")
        XCTAssertTrue(app.staticTexts["V1.0.20250419"].exists, "and the firmware")
        let serial = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Serial number'")).firstMatch
        let address = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi address'")).firstMatch
        for _ in 0..<4 where !(serial.exists && address.exists) { app.swipeUp() }          // the list only builds rows that have scrolled into view
        if !(serial.exists && address.exists) { snap("about-missing"); try? app.debugDescription.write(toFile: shots + "/about-tree.txt", atomically: true, encoding: .utf8) }
        XCTAssertTrue(serial.exists && address.exists, "both rows should be there")
        XCTAssertFalse(serial.label.contains("123456789012345"), "the serial number must not show in full until tapped: \(serial.label)")
        XCTAssertTrue(serial.label.contains("•••••••••••2345"), "it shows hidden, with only the last four characters: \(serial.label)")
        XCTAssertFalse(address.label.uppercased().contains("AA:BB:CC:DD:EE:FF"), "the Wi-Fi address is hidden too: \(address.label)")
        snap("about-hidden")

        serial.tap()
        XCTAssertTrue(serial.label.contains("123456789012345"), "tapping the serial number should reveal it: \(serial.label)")
        snap("about-serial-shown")
        serial.tap()
        XCTAssertFalse(serial.label.contains("123456789012345"), "tapping again should hide it: \(serial.label)")
    }
}

