import XCTest
@testable import AromaClone

final class AromaFrameTests: XCTestCase {
    private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private func data(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex[hex.index(hex.startIndex, offsetBy: $0)...hex.index(hex.startIndex, offsetBy: $0 + 1)], radix: 16)! })
    }

    // These byte strings are real messages captured from the vendor app / the diffuser.
    func testEncodesCapturedCommands() {
        XCTAssertEqual(hex(AromaFrame.setDiffuser(false).encoded()), "a5aaac5f570800c5ccca")
        XCTAssertEqual(hex(AromaFrame.setDiffuser(true).encoded()), "a5aaac5e570801c5ccca")
        XCTAssertEqual(hex(AromaFrame.setFan(false).encoded()), "a5aaac54570300c5ccca")
        XCTAssertEqual(hex(AromaFrame.setFan(true).encoded()), "a5aaac44570310c5ccca")
        XCTAssertEqual(hex(AromaFrame.read(.fan).encoded()), "a5aaac515203c5ccca")
    }

    func testAssemblesChunkedNotificationAndChecksIt() {
        var assembler = AromaFrameAssembler()
        let reply = data("a5aaac41520310c5ccca")                  // the diffuser's answer to "read fan": fan on
        XCTAssertTrue(assembler.feed(reply.prefix(4)).isEmpty)    // first piece: nothing complete yet
        let frames = assembler.feed(reply.dropFirst(4))
        XCTAssertEqual(frames, [AromaFrame(command: 0x52, parameter: 0x03, data: [0x10])])
    }

    func testIgnoresBadChecksumAndNoise() {
        var assembler = AromaFrameAssembler()
        let bad = data("ffee" + "a5aaac00520310c5ccca")         // noise, then a frame with a wrong checksum
        XCTAssertTrue(assembler.feed(bad).isEmpty)
        XCTAssertEqual(assembler.feed(data("a5aaac41520310c5ccca")).count, 1)   // still recovers
    }

    func testStatusFromCapturedReplies() {
        var status = DiffuserStatus()
        var assembler = AromaFrameAssembler()
        // read fan (on), read diffuser (on), and the status block carrying work 10 s / pause 60 s
        for hex in ["a5aaac41520310c5ccca", "a5aaac5b520801c5ccca"] {
            for frame in assembler.feed(data(hex)) { status.apply(frame) }
        }
        XCTAssertEqual(status.fanOn, true)
        XCTAssertEqual(status.diffuserOn, true)
        status.apply(AromaFrame(command: 0x53, parameter: 0x09, data: [0x01, 0x00, 0x0a, 0x00, 0x3c, 0x09, 0x00, 0x13, 0x00, 0x01]))
        XCTAssertEqual(status.workSeconds, 10)
        XCTAssertEqual(status.pauseSeconds, 60)
    }

    func testIgnoresNack() {
        var status = DiffuserStatus()
        status.apply(AromaFrame(command: 0x52, parameter: 0x10, data: Array("NACK".utf8)))   // Wi-Fi-only parameter over Bluetooth
        XCTAssertEqual(status, DiffuserStatus())
    }

    // MARK: Schedule (bytes verified on the real device)

    private let dayBlock = "0900130011000a003c" + "0000000011000a0078" + "0000000010000a0078" + "0000000010000a0078" + "0000000010000a0078"

    private func blockBytes(_ hex: String) -> [UInt8] { Array(data(hex)) }

    func testParsesAndRewritesADay() throws {
        let day = try XCTUnwrap(DaySchedule(bytes: blockBytes(dayBlock)))
        XCTAssertEqual(day.slots.count, 5)
        XCTAssertEqual(day.slots[0], ScheduleSlot(startHour: 9, startMinute: 0, endHour: 19, endMinute: 0, flags: 0x11, spraySeconds: 10, pauseSeconds: 60))
        XCTAssertTrue(day.slots[0].isEnabled)
        XCTAssertFalse(day.slots[2].isEnabled)                  // flags 0x10
        XCTAssertEqual(day.bytes, blockBytes(dayBlock))           // unchanged data round-trips exactly
    }

    func testEditingKeepsUnknownFlagBits() throws {
        var day = try XCTUnwrap(DaySchedule(bytes: blockBytes(dayBlock)))
        day.slots[2].isEnabled = true                            // 0x10 -> 0x11
        XCTAssertEqual(day.slots[2].flags, 0x11)
        day.slots[2].isEnabled = false
        XCTAssertEqual(day.slots[2].flags, 0x10)
    }

    func testScheduleWriteMatchesTheFrameSentToTheRealDevice() throws {
        var day = try XCTUnwrap(DaySchedule(bytes: blockBytes(dayBlock)))
        day.slots[0].spraySeconds = 12                           // the controlled test: Sunday, slot 1 spray 10 -> 12 s
        let frame = AromaFrame.writeSchedule(dayMask: WeekSchedule.mask(forDay: 6), day: day)
        XCTAssertEqual(hex(frame.encoded()),
                       "a5aaac3b5716400900130011000c003c0000000011000a00780000000010000a00780000000010000a00780000000010000a0078c5ccca")
    }

    func testReadsAWholeWeek() throws {
        let week = try XCTUnwrap(WeekSchedule(bytes: Array((0..<7).flatMap { _ in blockBytes(dayBlock) })))
        XCTAssertEqual(week.days.count, 7)
        var status = DiffuserStatus()
        status.apply(AromaFrame(command: 0x52, parameter: 0x15, data: Array((0..<7).flatMap { _ in blockBytes(dayBlock) })))
        XCTAssertEqual(status.schedule, week)
        XCTAssertNil(WeekSchedule(bytes: [1, 2, 3]))             // wrong length is rejected, not guessed at
    }
}
