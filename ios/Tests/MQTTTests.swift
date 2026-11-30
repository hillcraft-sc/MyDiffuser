import SwiftUI
import XCTest
@testable import MyDiffuser

final class MQTTTests: XCTestCase {
    private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    func testConnectWithLogin() {
        // 'MQTT' level 4, flags: clean session + username + password, keep-alive 30 s, client "a", user "u", password "p"
        XCTAssertEqual(hex(MQTT.connect(clientID: "a", username: "u", password: "p", keepAlive: 30)),
                       "101300044d51545404c2001e000161000175000170")
    }

    func testSubscribeAndPublishAndPing() {
        XCTAssertEqual(hex(MQTT.subscribe(packetID: 1, filters: ["a/b"])), "820800010003612f6200")
        XCTAssertEqual(hex(MQTT.publish(topic: "t", payload: Data("ON".utf8))), "3005000174" + "4f4e")
        XCTAssertEqual(hex(MQTT.publish(topic: "t", payload: Data(), retain: true)), "3103000174")
        XCTAssertEqual(hex(MQTT.pingRequest), "c000")
        XCTAssertEqual(hex(MQTT.disconnect), "e000")
    }

    func testLongPublishUsesMultiByteLength() {
        let payload = Data(repeating: 0x41, count: 200)               // 2 + 1 + 200 = 203 -> length bytes cb 01
        XCTAssertEqual(hex(MQTT.publish(topic: "t", payload: payload)).prefix(8), "30cb0100")
    }

    func testParsesPacketsArrivingInPieces() {
        var parser = MQTT.Parser()
        let connack = Data([0x20, 0x02, 0x00, 0x00])
        XCTAssertTrue(parser.feed(connack.prefix(3)).isEmpty)              // incomplete: nothing yet
        XCTAssertEqual(parser.feed(connack.dropFirst(3)), [.connectAck(returnCode: 0)])

        let topic = "aroma/x/fan/state"
        var body: [UInt8] = [0, UInt8(topic.utf8.count)] + Array(topic.utf8) + Array("ON".utf8)
        body = [0x30, UInt8(body.count)] + body
        let twice = Data(body + [0xD0, 0x00])                              // a publish followed by a ping response, in one read
        XCTAssertEqual(parser.feed(twice), [.publish(topic: topic, payload: Data("ON".utf8), qos: 0, packetID: nil), .pingResponse])
    }

    func testRefusedLoginIsReported() {
        var parser = MQTT.Parser()
        XCTAssertEqual(parser.feed(Data([0x20, 0x02, 0x00, 0x05])), [.connectAck(returnCode: 5)])     // 5 = not authorised
    }

    func testTopicParsing() {
        XCTAssertEqual(AromaTopics.parse(topic: "aroma/9c04/availability", payload: Data("online".utf8)), .availability(mac: "9c04", online: true))
        XCTAssertEqual(AromaTopics.parse(topic: "aroma/9c04/availability", payload: Data("offline".utf8)), .availability(mac: "9c04", online: false))
        XCTAssertEqual(AromaTopics.parse(topic: "aroma/9c04/fan/state", payload: Data("OFF".utf8)), .fan(mac: "9c04", on: false))
        XCTAssertEqual(AromaTopics.parse(topic: "aroma/9c04/diffuser/state", payload: Data("ON".utf8)), .diffuser(mac: "9c04", on: true))
        XCTAssertNil(AromaTopics.parse(topic: "aroma/bridge/x/status", payload: Data("online".utf8)))      // the bridge's own status is not a diffuser
        XCTAssertNil(AromaTopics.parse(topic: "aroma/9c04/fan/state", payload: Data("maybe".utf8)))         // unknown values are ignored
        XCTAssertNil(AromaTopics.parse(topic: "other/9c04/fan/state", payload: Data("ON".utf8)))
        XCTAssertEqual(AromaTopics.command(mac: "9c04", switchName: "fan"), "aroma/9c04/fan/set")
    }
}

final class ScheduleTopicTests: XCTestCase {
    private let dayHex = "0900130011000a003c" + "0000000011000a0078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"

    func testParsesADayPublishedByTheBridge() throws {
        let message = AromaTopics.parse(topic: "aroma/9c04/schedule/day/1", payload: Data(dayHex.utf8))
        guard case let .scheduleDay(mac, day, schedule)? = message else { return XCTFail("not parsed as a schedule day") }
        XCTAssertEqual(mac, "9c04")
        XCTAssertEqual(day, 1)                                              // Tuesday
        XCTAssertEqual(schedule.slots[0].spraySeconds, 10)
        XCTAssertEqual(schedule.slots[0].pauseSeconds, 60)
    }

    func testRejectsBadScheduleMessages() {
        XCTAssertNil(AromaTopics.parse(topic: "aroma/9c04/schedule/day/7", payload: Data(dayHex.utf8)))                      // there is no 8th day
        XCTAssertNil(AromaTopics.parse(topic: "aroma/9c04/schedule/day/0", payload: Data("zz".utf8)))                       // not hex
        XCTAssertNil(AromaTopics.parse(topic: "aroma/9c04/schedule/day/0", payload: Data(dayHex.dropLast(2).utf8)))         // too short
    }

    func testSetPayloadMatchesWhatTheBridgeExpects() throws {
        let bytes = stride(from: 0, to: dayHex.count, by: 2).map { UInt8(dayHex[dayHex.index(dayHex.startIndex, offsetBy: $0)...dayHex.index(dayHex.startIndex, offsetBy: $0 + 1)], radix: 16)! }
        let day = try XCTUnwrap(DaySchedule(bytes: bytes))
        XCTAssertEqual(AromaTopics.scheduleSetPayload(dayMask: 0x02, day: day), "02:" + dayHex)
        XCTAssertEqual(AromaTopics.scheduleSetPayload(dayMask: 0x7F, day: day), "7f:" + dayHex)
        XCTAssertEqual(AromaTopics.scheduleSet(mac: "9c04"), "aroma/9c04/schedule/set")
        XCTAssertEqual(AromaTopics.scheduleRefresh(mac: "9c04"), "aroma/9c04/schedule/refresh")
        XCTAssertTrue(AromaTopics.subscriptions.contains("aroma/+/schedule/day/+"))
    }
}

final class AppearanceTests: XCTestCase {
    func testStoredValuesMapToTheRightChoice() {
        XCTAssertEqual(AppModel.Appearance(stored: "dark"), .dark)
        XCTAssertEqual(AppModel.Appearance(stored: "light"), .light)
        XCTAssertEqual(AppModel.Appearance(stored: "system"), .system)
    }

    func testMissingOrUnreadableValuesFollowThePhone() {
        XCTAssertEqual(AppModel.Appearance(stored: nil), .system)
        XCTAssertEqual(AppModel.Appearance(stored: ""), .system)
        XCTAssertEqual(AppModel.Appearance(stored: "sepia"), .system)
    }

    func testOnlySystemLeavesTheColorSchemeToThePhone() {
        XCTAssertNil(AppModel.Appearance.system.colorScheme)
        XCTAssertEqual(AppModel.Appearance.light.colorScheme, .light)
        XCTAssertEqual(AppModel.Appearance.dark.colorScheme, .dark)
    }

    func testEveryChoiceHasADistinctTitle() {
        XCTAssertEqual(AppModel.Appearance.allCases.map(\.title), ["System", "Light", "Dark"])
    }
}
