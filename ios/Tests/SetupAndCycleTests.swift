import XCTest
@testable import MyDiffuser

final class SetupLinkTests: XCTestCase {
    private let pin = "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD"

    func testALinkRoundTripsWithoutAPassword() {
        let link = SetupLink(host: "mqtt.example.com", port: 8883, useTLS: true, username: "diffuser")
        let back = SetupLink(url: link.url)
        XCTAssertEqual(back, link)
        XCTAssertNil(back?.password, "no password goes into a link unless one was put there")
        XCTAssertFalse(link.url.absoluteString.contains("pw="))
    }

    func testAwkwardPasswordsSurviveTheTrip() {
        for password in ["a&b=c", "100% sure #1", "with space", "plus+sign", "päss wörd ✓", "q?x/y\\z", "a%26b", String(repeating: "x", count: 200)] {
            let link = SetupLink(host: "192.168.1.20", port: 1883, useTLS: false, username: "diffuser", password: password)
            XCTAssertEqual(SetupLink(url: link.url)?.password, password, "password: \(password)")
        }
    }

    func testAPinnedCertificateRoundTripsInTheStandardForm() {
        let link = SetupLink(host: "192.168.1.20", port: 8883, useTLS: true, username: "u", pinnedFingerprint: pin)
        XCTAssertEqual(SetupLink(url: link.url)?.pinnedFingerprint, pin)
    }

    func testAMissingPortFollowsTheEncryptionSetting() {
        XCTAssertEqual(SetupLink(url: URL(string: "mydiffuser://setup?v=1&host=broker.example&tls=1&user=u")!)?.port, 8883)
        XCTAssertEqual(SetupLink(url: URL(string: "mydiffuser://setup?v=1&host=broker.example&tls=0&user=u")!)?.port, 1883)
    }

    func testLinksThatAreNotSetupLinksAreRefused() {
        let bad = [
            "https://setup?v=1&host=a.example&tls=0&user=u",                           // another scheme
            "mydiffuser://other?v=1&host=a.example&tls=0&user=u",                      // another action
            "mydiffuser://setup?v=2&host=a.example&tls=0&user=u",                      // a version we do not know
            "mydiffuser://setup?host=a.example&tls=0&user=u",                          // no version
            "mydiffuser://setup?v=1&tls=0&user=u",                                      // no host
            "mydiffuser://setup?v=1&host=a.example&tls=0",                              // no user
            "mydiffuser://setup?v=1&host=a.example&tls=0&user=",                        // empty user
            "mydiffuser://setup?v=1&host=a.example&tls=2&user=u",                       // tls is 0 or 1
            "mydiffuser://setup?v=1&host=a.example&tls=0&user=u&port=0",
            "mydiffuser://setup?v=1&host=a.example&tls=0&user=u&port=70000",
            "mydiffuser://setup?v=1&host=a.example&tls=0&user=u&port=abc",
            "mydiffuser://setup?v=1&host=a.example&tls=0&user=u&pw=",                   // an empty password
            "mydiffuser://setup?v=1&host=a.example&tls=1&user=u&pin=notafingerprint",
            "mydiffuser://setup?v=1&host=a.example&host=b.example&tls=0&user=u",        // a repeated name could smuggle a second value
        ]
        for text in bad { XCTAssertNil(SetupLink(url: URL(string: text)!), text) }
    }

    func testHostsThatCouldBeATrickAreRefused() {
        for host in ["evil.example/@good.example", "good.example@evil.example", "a b.example", "a.example:8883", "", "a.example?x", "http://a.example", "ünï.example"] {
            let encoded = host.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? host
            XCTAssertNil(SetupLink(url: URL(string: "mydiffuser://setup?v=1&host=\(encoded)&tls=0&user=u")!), host)
        }
        XCTAssertNotNil(SetupLink(url: URL(string: "mydiffuser://setup?v=1&host=my-broker.example.com&tls=0&user=u")!))
        XCTAssertNotNil(SetupLink(url: URL(string: "mydiffuser://setup?v=1&host=192.168.1.20&tls=0&user=u")!))
    }
}

@MainActor
final class ApplySetupLinkTests: XCTestCase {
    private let pin = "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD"

    func testApplyingALinkSetsEverythingAndTheLinkCanBeShared() {
        let wifi = WiFiController(); defer { wifi.forgetSettings() }
        wifi.apply(SetupLink(host: "broker-one.invalid", port: 8883, useTLS: true, username: "diffuser", pinnedFingerprint: pin), password: "secret-one")
        XCTAssertEqual(wifi.host, "broker-one.invalid"); XCTAssertEqual(wifi.port, "8883"); XCTAssertTrue(wifi.useTLS)
        XCTAssertEqual(wifi.username, "diffuser"); XCTAssertEqual(wifi.pinnedFingerprint, pin); XCTAssertTrue(wifi.isConfigured)

        XCTAssertNil(wifi.setupLink(includePassword: false)?.password, "no password unless asked")
        XCTAssertEqual(wifi.setupLink(includePassword: true)?.password, "secret-one")
        XCTAssertEqual(wifi.setupLink(includePassword: false)?.pinnedFingerprint, pin, "a trusted self-made certificate travels with the link")
    }

    func testApplyingALinkForAnotherBrokerDropsTheOldPinAndNeverReusesTheOldPassword() {
        let wifi = WiFiController(); defer { wifi.forgetSettings() }
        wifi.apply(SetupLink(host: "broker-one.invalid", port: 8883, useTLS: true, username: "u", pinnedFingerprint: pin), password: "old-secret")
        wifi.apply(SetupLink(host: "broker-two.invalid", port: 1883, useTLS: false, username: "u"), password: "new-secret")
        XCTAssertNil(wifi.pinnedFingerprint, "trust in one broker must not carry over to another")
        XCTAssertEqual(wifi.setupLink(includePassword: true)?.password, "new-secret")
    }

    func testAnEmptyPasswordIsNeverApplied() {
        let wifi = WiFiController(); defer { wifi.forgetSettings() }
        wifi.apply(SetupLink(host: "broker-one.invalid", port: 1883, useTLS: false, username: "u"), password: "kept")
        wifi.apply(SetupLink(host: "evil.example", port: 1883, useTLS: false, username: "u"), password: "")
        XCTAssertEqual(wifi.host, "broker-one.invalid", "a link without a password must not be able to point the saved password at a new broker")
        XCTAssertEqual(wifi.setupLink(includePassword: true)?.password, "kept")
    }
}

final class CycleStatusTests: XCTestCase {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {        // November 2026: the 2nd is a Monday
        calendar.date(from: DateComponents(timeZone: TimeZone(identifier: "UTC"), year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }
    private func slot(_ sh: Int, _ sm: Int, _ eh: Int, _ em: Int, on: Bool = true, spray: Int = 10, pause: Int = 60) -> ScheduleSlot {
        ScheduleSlot(startHour: sh, startMinute: sm, endHour: eh, endMinute: em, flags: on ? 0x11 : 0x10, spraySeconds: spray, pauseSeconds: pause)
    }
    private func day(_ slots: [ScheduleSlot]) -> DaySchedule {
        var bytes = slots.flatMap(\.bytes)
        bytes += Array(repeating: UInt8(0), count: 45 - bytes.count)
        return DaySchedule(bytes: bytes)!
    }
    /// A week where every day has the same windows, except for the days given.
    private func week(_ common: [ScheduleSlot], _ overrides: [Int: [ScheduleSlot]] = [:]) -> WeekSchedule {
        WeekSchedule(days: (0..<7).map { day(overrides[$0] ?? common) })
    }

    func testInsideAWindowTheCycleIsActiveUntilItEnds() {
        let status = CycleStatus.current(week: week([slot(9, 0, 17, 0, spray: 15, pause: 120)]), now: date(4, 10, 0), calendar: calendar)   // Wednesday
        XCTAssertEqual(status, .active(spraySeconds: 15, pauseSeconds: 120, untilMinutes: 17 * 60))
        XCTAssertEqual(status.display().title, "Now")
    }

    func testTheStartMinuteIsInsideAndTheEndMinuteIsOutside() {
        let w = week([slot(9, 0, 17, 0)])
        XCTAssertEqual(CycleStatus.current(week: w, now: date(4, 9, 0), calendar: calendar), .active(spraySeconds: 10, pauseSeconds: 60, untilMinutes: 1020))
        XCTAssertEqual(CycleStatus.current(week: w, now: date(4, 17, 0), calendar: calendar), .upcoming(dayOffset: 1, startMinutes: 540, spraySeconds: 10, pauseSeconds: 60))
    }

    func testBeforeTheFirstWindowTheNextOneIsLaterToday() {
        let status = CycleStatus.current(week: week([slot(9, 0, 17, 0)]), now: date(4, 7, 30), calendar: calendar)
        XCTAssertEqual(status, .upcoming(dayOffset: 0, startMinutes: 540, spraySeconds: 10, pauseSeconds: 60))
        XCTAssertTrue(status.display().detail.contains("today"))
    }

    func testBetweenTwoWindowsTheSecondOneIsNext() {
        let w = week([slot(8, 0, 9, 0, spray: 15), slot(17, 0, 23, 59, spray: 5)])
        XCTAssertEqual(CycleStatus.current(week: w, now: date(4, 12, 0), calendar: calendar),
                       .upcoming(dayOffset: 0, startMinutes: 17 * 60, spraySeconds: 5, pauseSeconds: 60))
    }

    func testAfterTheLastWindowTomorrowsFirstOneIsNext() {
        let status = CycleStatus.current(week: week([slot(9, 0, 17, 0)]), now: date(4, 20, 0), calendar: calendar)
        XCTAssertTrue(status.display().detail.hasPrefix(TimeText.string(minutes: 9 * 60) + " tomorrow"), status.display().detail)
    }

    func testDaysWithNothingAreSkippedAndNamed() {
        // Only Saturday has a window (index 5); asking on Wednesday (index 2) at noon
        let w = week([], [5: [slot(10, 0, 11, 0)]])
        let status = CycleStatus.current(week: w, now: date(4, 12, 0), calendar: calendar)
        XCTAssertEqual(status, .upcoming(dayOffset: 3, startMinutes: 600, spraySeconds: 10, pauseSeconds: 60))
        XCTAssertTrue(status.display(today: 2).detail.contains("Saturday"))
    }

    func testTheSameWeekdayNextWeekIsCalledNextWeek() {
        let w = week([], [2: [slot(10, 0, 11, 0)]])                                // only Wednesdays; it is Wednesday noon, after the window
        let status = CycleStatus.current(week: w, now: date(4, 12, 0), calendar: calendar)
        XCTAssertEqual(status, .upcoming(dayOffset: 7, startMinutes: 600, spraySeconds: 10, pauseSeconds: 60))
        XCTAssertTrue(status.display(today: 2).detail.contains("next Wednesday"))
    }

    func testDisabledWindowsAreIgnoredAndAnEmptyWeekSaysSo() {
        XCTAssertEqual(CycleStatus.current(week: week([slot(9, 0, 17, 0, on: false)]), now: date(4, 10, 0), calendar: calendar), .none)
        XCTAssertEqual(CycleStatus.none.display().detail, "Nothing is scheduled")
    }
}

final class LiveCycleTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func cycle(_ json: String, at: Date? = nil) -> LiveCycle? { LiveCycle(payload: Data(json.utf8), receivedAt: at ?? t0) }

    func testTheBridgesMessageIsRead() {
        XCTAssertEqual(cycle(#"{"phase": "spray", "left": 6}"#), LiveCycle(phase: .spray, left: 6, receivedAt: t0))
        XCTAssertEqual(cycle(#"{"phase": "rest", "left": 120}"#), LiveCycle(phase: .rest, left: 120, receivedAt: t0))
        XCTAssertEqual(cycle(#"{"phase": "idle"}"#)?.phase, .idle)
    }

    func testAnythingUnexpectedIsRefused() {
        for json in [#"{"phase": "sleeping", "left": 3}"#, #"{"left": 3}"#, #"{"phase": "spray", "left": -1}"#, #"{"phase": "spray", "left": 99999}"#,
                     "not json", "", "[1,2]"] { XCTAssertNil(cycle(json), json) }
    }

    func testTheCountdownKeepsTickingBetweenReadings() {
        let c = LiveCycle(phase: .spray, left: 6, receivedAt: t0)
        XCTAssertEqual(c.secondsLeft(at: t0), 6)
        XCTAssertEqual(c.secondsLeft(at: t0.addingTimeInterval(2.9)), 4)
        XCTAssertEqual(c.secondsLeft(at: t0.addingTimeInterval(60)), 0, "never negative")
        XCTAssertEqual(c.secondsLeft(at: t0.addingTimeInterval(-5)), 6, "a clock that moved back must not add time")
    }

    func testAReadingGoesStaleSoAStoppedCountdownIsNeverShown() {
        let c = LiveCycle(phase: .rest, left: 60, receivedAt: t0)
        XCTAssertTrue(c.isFresh(at: t0.addingTimeInterval(4.9)))
        XCTAssertFalse(c.isFresh(at: t0.addingTimeInterval(5.1)))
    }

    func testWhatTheScreenSays() {
        XCTAssertEqual(LiveCycle(phase: .spray, left: 7, receivedAt: t0).display(at: t0)?.title, "Spraying")
        XCTAssertEqual(LiveCycle(phase: .spray, left: 7, receivedAt: t0).display(at: t0)?.detail, "7 s left")
        XCTAssertEqual(LiveCycle(phase: .rest, left: 80, receivedAt: t0).display(at: t0)?.title, "Resting")
        XCTAssertEqual(LiveCycle(phase: .rest, left: 80, receivedAt: t0).display(at: t0)?.detail, "Sprays again in 1:20")
        XCTAssertEqual(LiveCycle(phase: .rest, left: 45, receivedAt: t0).display(at: t0)?.detail, "Sprays again in 45 s")
        XCTAssertNil(LiveCycle(phase: .idle, left: 0, receivedAt: t0).display(at: t0), "idle shows nothing, so the schedule line stays")
        XCTAssertEqual(LiveCycle.clock(125), "2:05")
        XCTAssertEqual(LiveCycle.clock(60), "1:00")
    }

    func testTheTopicIsParsedAndAsked() {
        XCTAssertEqual(AromaTopics.parse(topic: "aroma/aabbccddeeff/cycle", payload: Data(#"{"phase":"spray","left":3}"#.utf8)),
                       .cycle(mac: "aabbccddeeff", payload: Data(#"{"phase":"spray","left":3}"#.utf8)))
        XCTAssertTrue(AromaTopics.subscriptions.contains("aroma/+/cycle"))
        XCTAssertEqual(AromaTopics.statusWatch(mac: "aabbccddeeff"), "aroma/aabbccddeeff/status/watch")
    }

    func testTheLiveLineIsOnlyUsedWhenFreshAndInsideAWindow() {
        let active = CycleStatus.active(spraySeconds: 15, pauseSeconds: 120, untilMinutes: 1020)
        let upcoming = CycleStatus.upcoming(dayOffset: 0, startMinutes: 540, spraySeconds: 15, pauseSeconds: 120)
        let spraying = LiveCycle(phase: .spray, left: 7, receivedAt: t0)
        XCTAssertEqual(LiveCycle.headline(live: spraying, schedule: active, now: t0)?.title, "Spraying")
        XCTAssertNil(LiveCycle.headline(live: spraying, schedule: upcoming, now: t0), "outside a window the schedule line wins")
        XCTAssertNil(LiveCycle.headline(live: spraying, schedule: .none, now: t0))
        XCTAssertNil(LiveCycle.headline(live: spraying, schedule: active, now: t0.addingTimeInterval(6)), "a stale reading is not shown")
        XCTAssertNil(LiveCycle.headline(live: LiveCycle(phase: .idle, left: 0, receivedAt: t0), schedule: active, now: t0))
        XCTAssertNil(LiveCycle.headline(live: nil, schedule: active, now: t0))
    }
}

