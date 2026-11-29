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
}
