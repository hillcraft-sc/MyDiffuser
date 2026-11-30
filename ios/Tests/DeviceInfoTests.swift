import XCTest
@testable import MyDiffuser

final class DeviceInfoTests: XCTestCase {
    /// Shaped like the real reply (20-byte model, 20-byte firmware, 2 bytes, 15-character serial; padded with zeros) but with made-up values.
    private func reply(model: String = "A6/Pro300_2_SEG", firmware: String = "V1.0.20250419", serial: String = "123456789012345") -> [UInt8] {
        func field(_ text: String, _ size: Int) -> [UInt8] { Array(text.utf8) + Array(repeating: 0, count: size - text.utf8.count) }
        return field(model, 20) + field(firmware, 20) + [0x01, 0x02] + Array(serial.utf8)
    }

    func testTheBluetoothReplyIsRead() {
        let info = DeviceInfo(infoBlock: reply())
        XCTAssertEqual(info?.model, "A6/Pro300_2_SEG")
        XCTAssertEqual(info?.firmware, "V1.0.20250419")
        XCTAssertEqual(info?.serial, "123456789012345")
    }

    func testAShorterReplyGivesOnlyWhatFits() {
        let info = DeviceInfo(infoBlock: Array(reply().prefix(40)))
        XCTAssertEqual(info?.model, "A6/Pro300_2_SEG"); XCTAssertEqual(info?.firmware, "V1.0.20250419"); XCTAssertNil(info?.serial)
        XCTAssertNil(DeviceInfo(infoBlock: Array(reply().prefix(39))))
        XCTAssertNil(DeviceInfo(infoBlock: []))
    }

    func testBytesThatAreNotTextAreDroppedNotGuessed() {
        var bytes = reply(); bytes[42] = 0xFF; bytes[43] = 0x01                      // the serial is garbage
        let info = DeviceInfo(infoBlock: bytes)
        XCTAssertNil(info?.serial); XCTAssertEqual(info?.model, "A6/Pro300_2_SEG")
        XCTAssertNil(DeviceInfo(infoBlock: Array(repeating: 0, count: 57)), "an all-blank reply says nothing")
    }

    func testTheWifiAddressIsFormatted() {
        XCTAssertEqual(DeviceInfo(addressBlock: [0xaa, 0xbb, 0xcc, 0x0d, 0xee, 0xff])?.wifiMAC, "aa:bb:cc:0d:ee:ff")
        XCTAssertEqual(DeviceInfo(addressBlock: [0xaa, 0xbb, 0xcc, 0x0d, 0xee, 0xff])?.displayAddress, "AA:BB:CC:0D:EE:FF")
        XCTAssertNil(DeviceInfo(addressBlock: [1, 2, 3]))
    }

    func testTheBridgesMessageIsRead() {
        let full = Data(#"{"firmware":"V1.0.20250419","model":"A6/Pro300_2_SEG","serial":"123456789012345","wifiMac":"aa:bb:cc:dd:ee:ff"}"#.utf8)
        XCTAssertEqual(DeviceInfo(payload: full), DeviceInfo(model: "A6/Pro300_2_SEG", firmware: "V1.0.20250419", serial: "123456789012345", wifiMAC: "aa:bb:cc:dd:ee:ff"))
        XCTAssertEqual(DeviceInfo(payload: Data(#"{"model":"X1"}"#.utf8))?.model, "X1", "fields the diffuser did not give are simply missing")
    }

    func testOddOrMaliciousMessagesAreIgnoredFieldByField() {
        let tricky = Data(#"{"model": 5, "firmware": "bad\u0000text", "serial": "éé", "wifiMac": "ok", "extra": [1,2]}"#.utf8)
        let info = DeviceInfo(payload: tricky)
        XCTAssertNil(info?.model, "a number is not a model"); XCTAssertNil(info?.firmware, "control characters are refused"); XCTAssertNil(info?.serial, "non-ASCII is refused")
        XCTAssertEqual(info?.wifiMAC, "ok")
        XCTAssertNil(DeviceInfo(payload: Data("not json".utf8))); XCTAssertNil(DeviceInfo(payload: Data("{}".utf8))); XCTAssertNil(DeviceInfo(payload: Data("[1]".utf8)))
        XCTAssertNil(DeviceInfo(model: String(repeating: "x", count: 65)).model, "absurdly long values are refused")
    }

    func testSerialsAreHiddenExceptTheLastFour() {
        XCTAssertEqual(DeviceInfo.hidden("123456789012345"), "•••••••••••2345")
        XCTAssertEqual(DeviceInfo.hidden("1234"), "••••", "a value no longer than the visible part is fully hidden")
        XCTAssertEqual(DeviceInfo.hidden(""), "")
    }

    func testPartialUpdatesNeverEraseWhatIsKnown() {
        let known = DeviceInfo(model: "M", firmware: "F", serial: "S")
        XCTAssertEqual(known.merging(DeviceInfo(wifiMAC: "aa:bb:cc:dd:ee:ff")), DeviceInfo(model: "M", firmware: "F", serial: "S", wifiMAC: "aa:bb:cc:dd:ee:ff"))
        XCTAssertEqual(known.merging(DeviceInfo(firmware: "F2")).firmware, "F2", "a newer value replaces the old one")
        XCTAssertEqual(known.merging(nil), known)
    }

    func testTheCacheKeepsTheLastDetails() {
        DeviceInfoCache.clear(); defer { DeviceInfoCache.clear() }
        XCTAssertNil(DeviceInfoCache.load())
        DeviceInfoCache.save(DeviceInfo(model: "M", firmware: "F", serial: "S"))
        DeviceInfoCache.save(DeviceInfo(wifiMAC: "aa:bb:cc:dd:ee:ff"))                 // a later, partial update
        XCTAssertEqual(DeviceInfoCache.load(), DeviceInfo(model: "M", firmware: "F", serial: "S", wifiMAC: "aa:bb:cc:dd:ee:ff"))
    }

    func testFramesFromTheDiffuserFillTheStatus() {
        var status = DiffuserStatus()
        status.apply(AromaFrame(command: 0x52, parameter: 0x0d, data: reply()))
        status.apply(AromaFrame(command: 0x52, parameter: 0x0c, data: [0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff]))
        XCTAssertEqual(status.info, DeviceInfo(model: "A6/Pro300_2_SEG", firmware: "V1.0.20250419", serial: "123456789012345", wifiMAC: "aa:bb:cc:dd:ee:ff"))
    }

    func testTheInfoTopicIsParsedAndSubscribed() {
        let payload = Data(#"{"model":"X1"}"#.utf8)
        XCTAssertEqual(AromaTopics.parse(topic: "aroma/aabbccddeeff/info", payload: payload), .info(mac: "aabbccddeeff", payload: payload))
        XCTAssertTrue(AromaTopics.subscriptions.contains("aroma/+/info"))
    }

    // MARK: Sharing what one phone learned over Bluetooth

    func testTheInfoTopicComesFromTheWifiAddress() {
        XCTAssertEqual(AromaTopics.infoTopic(wifiMAC: "aa:bb:cc:dd:ee:ff"), "aroma/aabbccddeeff/info")
        XCTAssertEqual(AromaTopics.infoTopic(wifiMAC: "AA-BB-CC-DD-EE-FF"), "aroma/aabbccddeeff/info")
        for bad in ["", "aa:bb", "aa:bb:cc:dd:ee:ff:00", "zz:bb:cc:dd:ee:ff", "aa/bb/cc/dd/ee/ff", "aa:bb:cc:dd:ee:f#"] { XCTAssertNil(AromaTopics.infoTopic(wifiMAC: bad), bad) }
    }

    func testTheSharedMessageUsesTheBridgesFormatAndOnlyWhatIsKnown() throws {
        let info = DeviceInfo(model: "A6/Pro300_2_SEG", firmware: "V1.0.20250419", serial: "123456789012345", wifiMAC: "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(info.sharePayload, #"{"firmware":"V1.0.20250419","model":"A6/Pro300_2_SEG","serial":"123456789012345","wifiMac":"aa:bb:cc:dd:ee:ff"}"#)
        XCTAssertEqual(DeviceInfo(model: "M", wifiMAC: "aa:bb:cc:dd:ee:ff").sharePayload, #"{"model":"M","wifiMac":"aa:bb:cc:dd:ee:ff"}"#)
        XCTAssertNil(DeviceInfo().sharePayload)
        XCTAssertEqual(DeviceInfo(payload: Data(try XCTUnwrap(info.sharePayload).utf8)), info, "what one phone stores, another reads back unchanged")
    }

    func testAPhoneSharesOnlyWhatTheBrokerLacks() {
        let mine = DeviceInfo(model: "M", firmware: "F", serial: "S", wifiMAC: "aa:bb:cc:dd:ee:ff")
        XCTAssertTrue(mine.needsSharing(brokerHas: nil), "nothing on the broker yet")
        XCTAssertTrue(mine.needsSharing(brokerHas: DeviceInfo(model: "M")), "the broker has only part of it")
        XCTAssertTrue(mine.needsSharing(brokerHas: DeviceInfo(model: "M", firmware: "OLD", serial: "S", wifiMAC: "aa:bb:cc:dd:ee:ff")), "a newer firmware is news")
        XCTAssertFalse(mine.needsSharing(brokerHas: mine), "it already has everything: nothing to say")
        XCTAssertFalse(mine.needsSharing(brokerHas: DeviceInfo(model: "M", firmware: "F", serial: "S", wifiMAC: "aa:bb:cc:dd:ee:ff", )))
        XCTAssertFalse(DeviceInfo(model: "M").needsSharing(brokerHas: nil), "without the diffuser's address there is no topic to store it under")
        XCTAssertFalse(DeviceInfo(wifiMAC: "aa:bb:cc:dd:ee:ff").needsSharing(brokerHas: nil), "and details without even a model are not worth storing")
    }

    func testTheRetainedFlagIsSetOnAStoredMessage() {
        let kept = MQTT.publish(topic: "t", payload: Data("x".utf8), retain: true)
        let plain = MQTT.publish(topic: "t", payload: Data("x".utf8))
        XCTAssertEqual(kept[0] & 0x01, 1); XCTAssertEqual(plain[0] & 0x01, 0)
    }

    func testRememberedDetailsOnlySeedAnEmptyBrokerAfterItHasHadTimeToAnswer() {
        let broker = DeviceInfo(model: "M", firmware: "NEWER", serial: "S", wifiMAC: "aa:bb:cc:dd:ee:ff")
        XCTAssertTrue(DeviceInfo.rememberedDetailsMaySeedBroker(brokerHas: nil, secondsConnected: 5))
        XCTAssertFalse(DeviceInfo.rememberedDetailsMaySeedBroker(brokerHas: nil, secondsConnected: 4.9), "the broker's own copy may not have arrived yet")
        XCTAssertFalse(DeviceInfo.rememberedDetailsMaySeedBroker(brokerHas: broker, secondsConnected: 60), "a stale remembered copy must never overwrite what the broker holds")
        XCTAssertFalse(DeviceInfo.rememberedDetailsMaySeedBroker(brokerHas: nil, secondsConnected: 0))
    }
}

