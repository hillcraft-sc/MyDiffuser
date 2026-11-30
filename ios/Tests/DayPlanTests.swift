import XCTest
@testable import MyDiffuser

final class DayPlanTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { UInt8(hex[hex.index(hex.startIndex, offsetBy: $0)...hex.index(hex.startIndex, offsetBy: $0 + 1)], radix: 16)! }
    }
    // The day as it really is on the diffuser: slot 1 = 09:00-19:00 on, slot 2 = enabled but empty (00:00-00:00), slots 3-5 off and empty.
    private let realDayHex = "0900130011000a003c" + "0000000011000a0078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"
    private func realDay() -> DaySchedule { DaySchedule(bytes: bytes(realDayHex))! }

    func testOnlyUsedSlotsBecomeWindows() {
        let plan = DayPlan(realDay())
        XCTAssertEqual(plan.windows.count, 1)                                // the empty-but-enabled slot 2 is not shown
        XCTAssertEqual(plan.windows[0].startMinutes, 9 * 60)
        XCTAssertEqual(plan.windows[0].endMinutes, 19 * 60)
        XCTAssertEqual(plan.windows[0].spraySeconds, 10)
        XCTAssertEqual(plan.windows[0].pauseSeconds, 60)
        XCTAssertTrue(plan.isValid)
    }

    func testUntouchedPlanWritesBackExactlyWhatWasRead() {
        let plan = DayPlan(realDay())
        XCTAssertEqual(plan.toDaySchedule().bytes, bytes(realDayHex))
        XCTAssertFalse(plan.hasChanges)
    }

    func testEditingOneWindowChangesOnlyItsSlot() {
        var plan = DayPlan(realDay())
        plan.update(slot: 0) { $0.spraySeconds = 15; $0.pauseSeconds = 120; $0.endMinutes = 18 * 60 + 30 }
        let written = plan.toDaySchedule().bytes
        XCTAssertEqual(Array(written[0..<9]), [9, 0, 18, 30, 0x11, 0x00, 15, 0x00, 120])
        XCTAssertEqual(Array(written[9...]), Array(bytes(realDayHex)[9...]), "the other four slots must be untouched")
        XCTAssertTrue(plan.hasChanges)
    }

    func testAddingAWindowUsesAnUnusedSlotAndPrefersASwitchedOffOne() throws {
        var plan = DayPlan(realDay())
        let added = try XCTUnwrap(plan.addWindow())
        XCTAssertEqual(added.slot, 2)                                         // slot 3 (off) before slot 2 (enabled but empty)
        XCTAssertEqual(added.spraySeconds, 10)
        XCTAssertEqual(plan.windows.count, 2)
        let day = plan.toDaySchedule()
        XCTAssertEqual(Array(day.slots[2].bytes[0..<5]), [9, 0, 17, 0, 0x11])
        XCTAssertEqual(day.slots[1], realDay().slots[1], "the enabled-but-empty slot 2 must be left alone")
    }

    func testCannotAddMoreThanFiveAndStopsCleanly() {
        var plan = DayPlan(realDay())
        for _ in 0..<10 { plan.addWindow() }
        XCTAssertEqual(plan.windows.count, 5)
        XCTAssertFalse(plan.canAddWindow)
        XCTAssertNil(plan.addWindow())
    }

    func testRemovingAWindowEmptiesAndSwitchesOffItsSlot() {
        var plan = DayPlan(realDay())
        plan.removeWindow(slot: 0)
        let slot = plan.toDaySchedule().slots[0]
        XCTAssertEqual([slot.startHour, slot.startMinute, slot.endHour, slot.endMinute], [0, 0, 0, 0])
        XCTAssertFalse(slot.isEnabled)
        XCTAssertEqual(slot.flags, 0x10)                                      // the other flag bits are kept
        XCTAssertTrue(DayPlan(plan.toDaySchedule()).windows.isEmpty)           // reads back as no windows
    }

    func testValidation() {
        var plan = DayPlan(realDay())
        plan.update(slot: 0) { $0.endMinutes = 8 * 60 }                       // ends before it starts
        XCTAssertFalse(plan.isValid)

        var overlapping = DayPlan(realDay())
        let second = overlapping.addWindow()!                                  // 09:00-17:00 overlaps 09:00-19:00
        XCTAssertFalse(overlapping.isValid)
        overlapping.update(slot: second.slot) { $0.startMinutes = 19 * 60; $0.endMinutes = 21 * 60 }
        XCTAssertTrue(overlapping.isValid, "back-to-back windows are fine")
        overlapping.update(slot: second.slot) { $0.isEnabled = false; $0.startMinutes = 10 * 60; $0.endMinutes = 12 * 60 }
        XCTAssertTrue(overlapping.isValid, "a switched-off window cannot clash")
    }

    func testDisabledButConfiguredWindowsAreKept() {
        var day = realDay()
        day.slots[3] = ScheduleSlot(startHour: 20, startMinute: 0, endHour: 22, endMinute: 0, flags: 0x10, spraySeconds: 5, pauseSeconds: 30)
        let plan = DayPlan(day)
        XCTAssertEqual(plan.windows.count, 2)
        XCTAssertFalse(plan.window(slot: 3)!.isEnabled)
        XCTAssertEqual(plan.toDaySchedule(), day)
    }

    func testTextAndCalendarHelpers() {
        XCTAssertEqual(TimeText.duration(seconds: 10), "10 s")
        XCTAssertEqual(TimeText.duration(seconds: 120), "2 min")
        XCTAssertEqual(TimeText.duration(seconds: 90), "1 min 30 s")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
        XCTAssertEqual(WeekSchedule.todayIndex(date(2026, 11, 29), calendar: calendar), 6)   // a Sunday
        XCTAssertEqual(WeekSchedule.todayIndex(date(2026, 11, 30), calendar: calendar), 0)   // the Monday after
        XCTAssertEqual(WeekSchedule.todayIndex(date(2026, 12, 4), calendar: calendar), 4)    // a Friday
        XCTAssertEqual(WeekSchedule.mask(forDays: WeekSchedule.weekdayIndexes), 0x1F)
        XCTAssertEqual(WeekSchedule.mask(forDays: WeekSchedule.weekendIndexes), 0x60)
        XCTAssertEqual(WeekSchedule.mask(forDays: Set(0..<7)), 0x7F)
    }
}

final class DayPlanMessageTests: XCTestCase {
    func testMidnightEndGetsAHelpfulMessage() {
        var day = DaySchedule(bytes: Array(repeating: 0, count: 45))!
        day.slots[0] = ScheduleSlot(startHour: 17, startMinute: 0, endHour: 0, endMinute: 0, flags: 0x11, spraySeconds: 5, pauseSeconds: 60)
        // start 17:00, end 00:00 is the same as "unused" to the diffuser's format (start != end is what makes it a window), so it IS a window here
        let plan = DayPlan(day)
        XCTAssertEqual(plan.windows.count, 1)
        XCTAssertFalse(plan.isValid)
        XCTAssertTrue(plan.issues.joined().contains("11:59 PM"), "tell the user how to run until the end of the day")
    }
}
