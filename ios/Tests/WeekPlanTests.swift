import XCTest
@testable import AromaClone

final class WeekPlanTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { UInt8(hex[hex.index(hex.startIndex, offsetBy: $0)...hex.index(hex.startIndex, offsetBy: $0 + 1)], radix: 16)! }
    }
    private let tail = "0000000011000a0078" + String(repeating: "0000000010000a0078", count: 3)         // slots 2-5 exactly as on the real diffuser (slot 2 enabled but empty)
    private func day(spray: Int, pause: Int, start: (Int, Int) = (9, 0), end: (Int, Int) = (19, 0)) -> DaySchedule {
        let first = ScheduleSlot(startHour: start.0, startMinute: start.1, endHour: end.0, endMinute: end.1, flags: 0x11, spraySeconds: spray, pauseSeconds: pause)
        return DaySchedule(bytes: first.bytes + bytes(tail))!
    }
    /// Mon, Wed, Thu, Fri, Sat: 10 s / 60 s;  Tue: 5 s / 30 s;  Sun: 15 s / 120 s  (the real diffuser, all 09:00-19:00)
    private func realWeek() -> WeekSchedule {
        var days = Array(repeating: day(spray: 10, pause: 60), count: 7)
        days[1] = day(spray: 5, pause: 30); days[6] = day(spray: 15, pause: 120)
        return WeekSchedule(days: days)
    }

    func testIdenticalWindowsOnSeveralDaysBecomeOneSchedule() {
        let plan = WeekPlan(realWeek())
        XCTAssertEqual(plan.entries.count, 3)
        XCTAssertEqual(plan.entries.map(\.days), [[0, 2, 3, 4, 5], [1], [6]].map(Set.init))
        let main = plan.entries.first { $0.days.count == 5 }!
        XCTAssertEqual(main.timeText.isEmpty, false)
        XCTAssertEqual(main.spraySeconds, 10); XCTAssertEqual(main.pauseSeconds, 60)
        XCTAssertEqual(plan.entries.first { $0.days == [1] }!.spraySeconds, 5)
    }

    func testUntouchedPlanNeedsNoWrites() {
        let plan = WeekPlan(realWeek())
        XCTAssertTrue(plan.changes().isEmpty)
        XCTAssertFalse(plan.hasChanges)
        XCTAssertEqual(plan.resultingDays(), realWeek().days, "reading and rebuilding must reproduce the week byte for byte")
    }

    func testChangingTheCycleTouchesOnlyThoseDays() throws {
        var plan = WeekPlan(realWeek())
        var main = plan.entries.first { $0.days.count == 5 }!
        main.spraySeconds = 12
        plan.replace(plan.entries.first { $0.days.count == 5 }!, with: main)
        let changes = plan.changes()
        XCTAssertEqual(changes.count, 1, "five identical days need one write")
        XCTAssertEqual(changes[0].days, [0, 2, 3, 4, 5])
        XCTAssertEqual(changes[0].mask, 0b0111101)                              // Mon, Wed, Thu, Fri, Sat
        XCTAssertEqual(changes[0].block, day(spray: 12, pause: 60), "only the spray time differs; every other byte, including the empty slots, is as before")
    }

    func testRemovingADayFromASchedule() {
        var plan = WeekPlan(realWeek())
        var main = plan.entries.first { $0.days.count == 5 }!
        main.days.remove(5)                                                     // no more on Saturday
        plan.replace(plan.entries.first { $0.days.count == 5 }!, with: main)
        let changes = plan.changes()
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].days, [5])
        XCTAssertTrue(DayPlan(changes[0].block).windows.isEmpty, "Saturday ends up with no windows")
    }

    func testAddingAWeekendEveningScheduleGivesSaturdayAndSundayDifferentBlocks() {
        var plan = WeekPlan(realWeek())
        var evening = ScheduleEntry.newEntry()
        evening.startMinutes = 20 * 60; evening.endMinutes = 22 * 60; evening.days = WeekSchedule.weekendIndexes
        XCTAssertTrue(plan.issues(for: evening).isEmpty)
        plan.replace(nil, with: evening)
        let changes = plan.changes()
        XCTAssertEqual(Set(changes.flatMap(\.days)), [5, 6])                    // only the weekend is touched
        XCTAssertEqual(changes.count, 2, "Saturday and Sunday have different first windows, so two writes")
        for change in changes { XCTAssertEqual(DayPlan(change.block).windows.count, 2) }
    }

    func testNewScheduleOnTheSameDaysAsAnExistingOneKeepsTheOldBytes() {
        var plan = WeekPlan(realWeek())
        var extra = ScheduleEntry.newEntry()
        extra.startMinutes = 21 * 60; extra.endMinutes = 22 * 60; extra.days = [0]
        plan.replace(nil, with: extra)
        let changes = plan.changes()
        XCTAssertEqual(changes.count, 1); XCTAssertEqual(changes[0].days, [0])
        XCTAssertEqual(Array(changes[0].block.bytes[0..<9]), day(spray: 10, pause: 60).slots[0].bytes, "Monday's existing window is untouched")
    }

    func testOverlapAndOtherChecks() {
        let plan = WeekPlan(realWeek())
        var clash = ScheduleEntry.newEntry()                                   // 09:00-17:00 every day: overlaps 09:00-19:00
        XCTAssertTrue(plan.issues(for: clash).joined().contains("overlaps"))
        clash.startMinutes = 19 * 60; clash.endMinutes = 21 * 60
        XCTAssertTrue(plan.issues(for: clash).isEmpty, "starting exactly when the other ends is fine")

        var backwards = ScheduleEntry.newEntry(); backwards.startMinutes = 18 * 60; backwards.endMinutes = 8 * 60
        XCTAssertFalse(plan.issues(for: backwards).isEmpty)

        var midnight = ScheduleEntry.newEntry(); midnight.startMinutes = 20 * 60; midnight.endMinutes = 0
        XCTAssertTrue(plan.issues(for: midnight).joined().contains("11:59 PM"))

        var noDays = ScheduleEntry.newEntry(); noDays.days = []; noDays.startMinutes = 21 * 60; noDays.endMinutes = 22 * 60
        XCTAssertTrue(plan.issues(for: noDays).joined().contains("at least one day"))

        var off = ScheduleEntry.newEntry(); off.isEnabled = false                // a switched-off schedule cannot clash
        XCTAssertTrue(plan.issues(for: off).isEmpty)
    }

    func testAnEditedScheduleDoesNotClashWithItself() {
        let plan = WeekPlan(realWeek())
        var main = plan.entries.first { $0.days.count == 5 }!
        main.endMinutes = 20 * 60
        XCTAssertTrue(plan.issues(for: main, replacing: plan.entries.first { $0.days.count == 5 }).isEmpty)
    }

    func testAtMostFiveSchedulesPerDay() {
        var plan = WeekPlan(realWeek())
        for hour in [1, 3, 5, 21] {                                              // Monday already has 1; this makes 5
            var entry = ScheduleEntry.newEntry(); entry.days = [0]; entry.startMinutes = hour * 60; entry.endMinutes = hour * 60 + 30
            XCTAssertTrue(plan.issues(for: entry).isEmpty, "schedule \(hour) should fit")
            plan.replace(nil, with: entry)
        }
        var sixth = ScheduleEntry.newEntry(); sixth.days = [0]; sixth.startMinutes = 23 * 60; sixth.endMinutes = 23 * 60 + 30
        XCTAssertTrue(plan.issues(for: sixth).joined().contains("most the diffuser can hold"))
        XCTAssertNotNil(plan.resultingDays())
        plan.replace(nil, with: sixth)
        XCTAssertNil(plan.resultingDays(), "a sixth window on one day cannot be written")
        XCTAssertTrue(plan.changes().isEmpty, "and nothing is offered for writing in that case")
    }

    func testDeletingASchedule() {
        var plan = WeekPlan(realWeek())
        let sunday = plan.entries.first { $0.days == [6] }!
        plan.remove(sunday)
        let changes = plan.changes()
        XCTAssertEqual(changes.count, 1); XCTAssertEqual(changes[0].days, [6])
        XCTAssertTrue(DayPlan(changes[0].block).windows.isEmpty)
    }

    func testSwitchingAScheduleOffKeepsItAsAnOffSchedule() {
        var plan = WeekPlan(realWeek())
        var sunday = plan.entries.first { $0.days == [6] }!
        sunday.isEnabled = false
        plan.replace(plan.entries.first { $0.days == [6] }!, with: sunday)
        let again = WeekPlan(WeekSchedule(days: plan.resultingDays()!))
        let off = again.entries.first { $0.days == [6] }
        XCTAssertNotNil(off); XCTAssertEqual(off?.isEnabled, false)
        XCTAssertEqual(off?.spraySeconds, 15, "its settings are remembered while it is off")
    }

    func testDayTextAndCalendarOrder() {
        var e = ScheduleEntry.newEntry()
        XCTAssertEqual(e.daysText, "Every day")
        e.days = WeekSchedule.weekdayIndexes; XCTAssertEqual(e.daysText, "Weekdays")
        e.days = WeekSchedule.weekendIndexes; XCTAssertEqual(e.daysText, "Weekends")
        e.days = [0, 2, 4]; XCTAssertEqual(e.daysText, "Mon, Wed, Fri")
        e.days = [0, 1, 2, 3, 4, 5]; XCTAssertEqual(e.daysText, "Mon–Sat")
        e.days = [0, 2, 3, 4]; XCTAssertEqual(e.daysText, "Mon, Wed–Fri")
        e.days = [0, 6]; XCTAssertEqual(e.daysText, "Mon, Sun")
        e.days = [1, 2]; XCTAssertEqual(e.daysText, "Tue, Wed")
        var us = Calendar(identifier: .gregorian); us.firstWeekday = 1
        var eu = Calendar(identifier: .gregorian); eu.firstWeekday = 2
        XCTAssertEqual(WeekSchedule.displayOrder(calendar: us), [6, 0, 1, 2, 3, 4, 5])      // Sunday first
        XCTAssertEqual(WeekSchedule.displayOrder(calendar: eu), [0, 1, 2, 3, 4, 5, 6])      // Monday first
    }
}

final class WeekPlanIdentityTests: XCTestCase {
    func testRebuildingThePlanGivesTheSameEntriesTheSameIdentity() {
        // The screen rebuilds the plan whenever it refreshes. If entries got new random ids every time, "is this the entry being edited?" could not be answered.
        let day = DaySchedule(bytes: [9, 0, 19, 0, 0x11, 0, 10, 0, 60] + Array(repeating: UInt8(0), count: 36))!
        let week = WeekSchedule(days: Array(repeating: day, count: 7))
        XCTAssertEqual(WeekPlan(week).entries.map(\.id), WeekPlan(week).entries.map(\.id))
    }
}

final class WeekPlanRegressionTests: XCTestCase {
    private func weekOf(_ days: [DaySchedule]) -> WeekSchedule { WeekSchedule(days: days) }
    private func day(spray: Int) -> DaySchedule {
        DaySchedule(bytes: ScheduleSlot(startHour: 9, startMinute: 0, endHour: 19, endMinute: 0, flags: 0x11, spraySeconds: spray, pauseSeconds: 60).bytes + Array(repeating: UInt8(0), count: 36))!
    }

    // Found on a real phone: after a background refresh the editor compared a schedule with its own copy and refused to save it.
    func testEditingIsNeverReportedAsOverlappingItselfAfterTheListIsRebuilt() {
        let week = weekOf(Array(repeating: day(spray: 10), count: 7))
        let original = WeekPlan(week).entries[0]                          // what the user tapped
        let rebuilt = WeekPlan(week)                                       // what the screen builds again after a refresh
        var edited = original; edited.spraySeconds = 12
        XCTAssertTrue(rebuilt.issues(for: edited, replacing: original).isEmpty)
        var plan = rebuilt; plan.replace(original, with: edited)
        XCTAssertEqual(plan.entries.count, 1, "saving an edit must replace the schedule, not add a second one")
    }

    func testEditingStillWorksEvenIfTheIdIsStale() {
        let week = weekOf(Array(repeating: day(spray: 10), count: 7))
        var stale = WeekPlan(week).entries[0]; stale.id = "an-old-id-from-an-earlier-screen"
        var edited = stale; edited.spraySeconds = 15
        let plan = WeekPlan(week)
        XCTAssertTrue(plan.issues(for: edited, replacing: stale).isEmpty, "matched by content when the id no longer matches")
        var updated = plan; updated.replace(stale, with: edited)
        XCTAssertEqual(updated.entries.count, 1)
        var deleted = plan; deleted.remove(stale)
        XCTAssertTrue(deleted.entries.isEmpty)
    }

    func testANewScheduleStartsInAFreeSlotAndIsSaveable() {
        let plan = WeekPlan(weekOf(Array(repeating: day(spray: 10), count: 7)))        // 9 AM - 7 PM every day
        let fresh = ScheduleEntry.newEntry(avoiding: plan)
        XCTAssertEqual(fresh.startMinutes, 19 * 60, "it should start where the existing schedule ends")
        XCTAssertEqual(fresh.endMinutes, 21 * 60)
        XCTAssertTrue(plan.issues(for: fresh).isEmpty, "the suggested defaults must not clash with what is there")
        XCTAssertTrue(fresh.id.hasPrefix("new-"))
    }

    func testANewScheduleUsesAnEarlierGapWhenTheEveningIsTaken() {
        let late = DaySchedule(bytes: ScheduleSlot(startHour: 18, startMinute: 0, endHour: 23, endMinute: 59, flags: 0x11, spraySeconds: 10, pauseSeconds: 60).bytes + Array(repeating: UInt8(0), count: 36))!
        let plan = WeekPlan(WeekSchedule(days: Array(repeating: late, count: 7)))
        let fresh = ScheduleEntry.newEntry(avoiding: plan)
        XCTAssertEqual(fresh.startMinutes, 6 * 60)
        XCTAssertTrue(plan.issues(for: fresh).isEmpty)
    }

    func testTheFirstEverScheduleKeepsTheNineToFiveDefault() {
        let empty = WeekPlan(WeekSchedule(days: Array(repeating: DaySchedule(bytes: Array(repeating: 0, count: 45))!, count: 7)))
        let fresh = ScheduleEntry.newEntry(avoiding: empty)
        XCTAssertEqual([fresh.startMinutes, fresh.endMinutes], [9 * 60, 17 * 60])
    }

    func testTheOverlapMessageSaysWhatToDo() {
        let plan = WeekPlan(weekOf(Array(repeating: day(spray: 10), count: 7)))
        var clash = ScheduleEntry.newEntry(); clash.startMinutes = 10 * 60; clash.endMinutes = 11 * 60
        let text = plan.issues(for: clash).joined()
        XCTAssertTrue(text.contains("overlaps another schedule"))
        XCTAssertTrue(text.contains("Every day"), "it names the days")
        XCTAssertTrue(text.contains("edit that schedule instead"))
    }

    func testIdsAreContentBased() {
        let a = ScheduleEntry(startMinutes: 540, endMinutes: 1140, isEnabled: true, spraySeconds: 10, pauseSeconds: 60, days: [0, 1])
        let b = ScheduleEntry(startMinutes: 540, endMinutes: 1140, isEnabled: true, spraySeconds: 10, pauseSeconds: 60, days: [1, 0])
        let c = ScheduleEntry(startMinutes: 540, endMinutes: 1140, isEnabled: true, spraySeconds: 11, pauseSeconds: 60, days: [0, 1])
        XCTAssertEqual(a.id, b.id); XCTAssertNotEqual(a.id, c.id)
    }
}
