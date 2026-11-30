import XCTest
@testable import MyDiffuser

/// "Try the demo" is for people without a diffuser (and for App Review): it has to behave like a diffuser and has to touch nothing real.
@MainActor
final class DemoModeTests: XCTestCase {
    override func setUp() { ScheduleCache.clear(); DeviceInfoCache.clear() }
    override func tearDown() { ScheduleCache.clear(); DeviceInfoCache.clear() }

    func testTheDemoStartsOffAndOnlyBeginsWhenAsked() {
        let model = AppModel()
        XCTAssertFalse(model.isDemo)
        XCTAssertFalse(model.isReachable, "with no setup and no diffuser, nothing is reachable")
        model.startDemo()
        XCTAssertTrue(model.isDemo)
        XCTAssertTrue(model.isReachable, "the controls and the schedule editor need a reachable diffuser")
    }

    func testTheDemoDiffuserStartsOnAndTheSwitchesWork() {
        let model = AppModel(); model.startDemo()
        XCTAssertEqual(model.status.diffuserOn, true)
        XCTAssertEqual(model.status.fanOn, true)
        model.setFan(false)
        XCTAssertEqual(model.status.fanOn, false)
        XCTAssertEqual(model.status.diffuserOn, true, "the fan switch must not move the diffuser switch")
        model.setDiffuser(false)
        XCTAssertEqual(model.status.diffuserOn, false)
        XCTAssertEqual(model.cycleSummary?.title, "Off", "a switched-off diffuser says so, as a real one does")
        model.setDiffuser(true)
        XCTAssertEqual(model.status.diffuserOn, true)
    }

    func testTheDemoHasAnEditableScheduleAndDeviceDetails() throws {
        let model = AppModel(); model.startDemo()
        let week = try XCTUnwrap(model.scheduleSource.weekSchedule, "the Schedule tab needs a week to show")
        XCTAssertEqual(WeekPlan(week).entries.count, 3, "the demo week has three schedules")
        XCTAssertEqual(model.deviceInfo, .demo)
        XCTAssertNotNil(model.todaySummary)
        XCTAssertNotNil(model.liveCycle(at: Date()), "the pretend spray cycle runs")
    }

    func testTheDemoNeverBecomesTheLastScheduleSeen() throws {
        let model = AppModel(); model.startDemo()
        model.rememberSchedule(try XCTUnwrap(model.scheduleSource.weekSchedule))
        XCTAssertNil(ScheduleCache.load(), "pretend data must not be remembered as a real user's last schedule")
        XCTAssertNil(DeviceInfoCache.load(), "pretend details must not be remembered either")
    }

    func testARealScheduleIsStillRemembered() throws {
        let model = AppModel()
        let week = try XCTUnwrap(DemoScheduleSource().weekSchedule)
        model.rememberSchedule(week)
        XCTAssertEqual(ScheduleCache.load(), week, "outside the demo, the last schedule seen is still kept")
    }

    func testLeavingTheDemoLeavesNothingBehind() {
        let model = AppModel(); model.startDemo()
        model.setDiffuser(false)
        model.endDemo()
        XCTAssertFalse(model.isDemo)
        XCTAssertFalse(model.isReachable)
        XCTAssertNil(model.deviceInfo, "the pretend serial number is gone")
        XCTAssertNil(model.scheduleSource.weekSchedule, "the pretend schedule is gone")
        XCTAssertNil(model.cycleSummary, "no pretend cycle is shown")
    }

    func testTheDemoOpensAFreshPretendDiffuserEachTime() {
        let model = AppModel(); model.startDemo(); model.setFan(false); model.endDemo(); model.startDemo()
        XCTAssertEqual(model.status.fanOn, true, "a new demo starts from the beginning")
    }
}
