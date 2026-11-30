import XCTest

/// Walks through "Try the demo" the way an App Review tester would: a fresh app with nothing set up and no diffuser.
final class DemoModeUITests: XCTestCase {
    private var app: XCUIApplication!
    private var shots: String { ProcessInfo.processInfo.environment["SHOT_DIR"] ?? NSTemporaryDirectory() }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-resetWiFiSettings"]          // nothing set up, and no -demo: the demo has to be found in the app
        app.launch()
    }

    private func snap(_ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots + "/\(name).png")) }

    func testAFreshAppOffersTheDemoAndItWorksEndToEnd() {
        let offer = app.buttons["Try the demo"]
        XCTAssertTrue(offer.waitForExistence(timeout: 15), "a fresh app with no diffuser must offer the demo on the first screen")
        snap("demo-offer")
        offer.tap()

        XCTAssertTrue(app.staticTexts["Demo: a pretend diffuser"].waitForExistence(timeout: 5), "the demo says it is a demo")
        XCTAssertTrue(app.switches["Diffuser"].waitForExistence(timeout: 5), "the Diffuser switch shows")
        XCTAssertTrue(app.switches["Fan"].exists, "the Fan switch shows")
        XCTAssertFalse(app.buttons["Try the demo"].exists, "the offer goes away once the demo is on")
        snap("demo-control")

        app.switches["Fan"].tap()
        XCTAssertEqual(app.switches["Fan"].value as? String, "0", "the pretend fan switch turns off")

        app.tabBars.buttons["Schedule"].tap()
        XCTAssertTrue(app.staticTexts["Demo: a pretend diffuser"].waitForExistence(timeout: 5), "the schedule says the data is a demo")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'spray'")).firstMatch.waitForExistence(timeout: 10), "the demo shows schedule cards")
        snap("demo-schedule")

        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Model"].waitForExistence(timeout: 5) || app.staticTexts["About this diffuser"].exists, "the demo shows the About section")
        snap("demo-settings")

        app.tabBars.buttons["Control"].tap()
        app.buttons["Leave the demo"].tap()
        XCTAssertTrue(app.buttons["Try the demo"].waitForExistence(timeout: 5), "leaving the demo returns to the offer")
        XCTAssertFalse(app.switches["Diffuser"].exists, "no pretend controls remain")
    }
}
