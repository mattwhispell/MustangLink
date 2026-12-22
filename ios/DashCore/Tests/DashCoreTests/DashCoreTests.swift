import XCTest
@testable import DashCore

/// Frames copied from a Bluetooth capture of the HT500 with the engine running.
final class DashCoreTests: XCTestCase {
    private func hex(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }

    func testCommandsMatchCapture() {
        XCTAssertEqual(Command.version.bytes, hex("AD E1 00 8E"))
        XCTAssertEqual(Command.linkAdapter.bytes, hex("AD 47 00 F4"))
        XCTAssertEqual(Command.linkCar.bytes, hex("AD 48 00 F5"))
        XCTAssertEqual(Command.supportedPids.bytes, hex("AD 41 00 EE"))
        XCTAssertEqual(Command.clearPids.bytes, hex("AD 43 00 F0"))
        XCTAssertEqual(Command.setPids([0x13]).bytes, hex("AD 42 04 32 00 01 13 39"))
        XCTAssertEqual(Command.stream(true).bytes, hex("AD 46 01 01 F5"))
        XCTAssertEqual(Command.stream(false).bytes, hex("AD 46 01 00 F4"))
        XCTAssertEqual(Command.readTransTemp(handle: [0xE7, 0x07]).bytes, hex("AD 62 02 E7 07 FF"))
    }

    func testParserHandlesSplitJoinedAndDamagedFrames() {
        var parser = FrameParser()
        XCTAssertEqual(parser.feed(hex("DD 47 02")), [])
        let joined = parser.feed(hex("00 C1 00 E7 DA 46 04 00 01 0C 0A 20 5B DA 46 03 00 01 05 71 9A"))
        XCTAssertEqual(joined.count, 3)
        XCTAssertTrue(joined[0].isOK)
        // Junk text, a bad checksum and an impossible length are skipped; the good frame after them isn't.
        let mixed = parser.feed(Array("ELM327\r>".utf8) + hex("DA 46 03 00 01 04 6B 00 DA 46 FF FF DA 46 03 00 01 04 6B 93"))
        XCTAssertEqual(mixed, [Frame(isStatus: false, code: 0x46, payload: [0x01, 0x04, 0x6B])])
    }

    func testDecoding() {
        XCTAssertEqual(Readout.rpm.decode([0x0A, 0x20]), 648)
        XCTAssertEqual(Readout.coolant.decode([0x71])!, 163.4, accuracy: 0.01)
        XCTAssertEqual(Readout.volts.decode([0x38, 0x43])!, 14.403, accuracy: 0.0001)
        XCTAssertEqual(Readout.speed.decode([100])!, 62.14, accuracy: 0.01)
        XCTAssertEqual(Readout.fuel.decode([0xE2])!, 88.6, accuracy: 0.1)
        XCTAssertNil(Readout.rpm.decode([0x0A]))
        XCTAssertEqual(Readout.rpm.text(1648.4), "1648")
    }

    /// Answers like the adapter did in the capture.
    @MainActor private final class FakeAdapter {
        var session: Session!
        var sent: [UInt8] = []
        var carAnswers = true
        var streams = true
        let hex: (String) -> [UInt8]
        init(hex: @escaping (String) -> [UInt8]) { self.hex = hex }

        func write(_ bytes: [UInt8]) {
            sent.append(bytes[1])
            var reply: String
            switch bytes[1] {
            case 0xE1: reply = "DD E2 02 00 C1 00 82"
            case 0x47: reply = "DD 48 02 00 C1 00 E8"
            case 0x48: reply = carAnswers ? "DD 49 02 00 C1 00 E9" : "DD 49 02 00 C2 05 EF"
            case 0x41: reply = "DA 42 28 00 01 03 04 05 06 07 08 09 0C 0D 0E 0F 10 11 13 15 19 1C 1F 21 2E 2F 30 31 32 33 34 38 3C 3D 41 42 43 44 45 46 47 49 4A 4C 26"
            case 0x43: reply = "DD 44 02 00 C1 00 E4"
            case 0x42: reply = "DD 43 02 00 C1 00 E3"
            case 0x46: reply = "DD 47 02 00 C1 00 E7"
                if bytes[3] == 1, streams { reply += " DA 46 04 00 01 0C 0A 20 5B DA 46 03 00 01 05 71 9A" }
            case 0x61: reply = "DA 62 02 00 5B 04 9D"
            case 0x62: reply = "DA 63 0A 00 5B 04 00 00 00 00 00 4C 94 40 C6"
            default: XCTFail("unexpected command \(bytes)"); return
            }
            let data = hex(reply)
            Task { self.session.received(data) }
        }
    }

    @MainActor private func play(_ adapter: FakeAdapter) async -> (Error?, [Readout: Double]) {
        var values: [Readout: Double] = [:]
        var timing = Session.Timing()
        timing.firstTrans = .milliseconds(20)
        timing.stall = .milliseconds(300)
        timing.poll = .milliseconds(5)
        adapter.session = Session(timing: timing, write: adapter.write) { values[$0] = $1 }
        do { try await adapter.session.run() } catch { return (error, values) }
        return (nil, values)
    }

    @MainActor func testSessionStreamsAndReadsTransTemp() async {
        let adapter = FakeAdapter(hex: hex)
        let (error, values) = await play(adapter)
        XCTAssertEqual(error as? Session.Failure, .stalled)   // the fake sends one round of values, then goes quiet
        XCTAssertEqual(values[.rpm], 648)
        XCTAssertEqual(values[.coolant]!, 163.4, accuracy: 0.01)
        XCTAssertEqual(values[.trans]!, 178.14, accuracy: 0.01)   // what the official app showed for these bytes
        XCTAssertEqual(adapter.sent, [0xE1, 0x47, 0x48, 0x41, 0x43, 0x42, 0x46, 0x46, 0x61, 0x62, 0x43, 0x42, 0x46])
    }

    @MainActor func testSessionReportsIgnitionOffAndLostLink() async {
        let off = FakeAdapter(hex: hex)
        off.carAnswers = false
        let (error, _) = await play(off)
        XCTAssertEqual(error as? Session.Failure, .carNotAnswering)

        let lost = Session(write: { _ in }, onValue: { _, _ in })
        Task { lost.close() }
        do { try await lost.run() } catch { XCTAssertEqual(error as? Session.Failure, .linkLost) }
    }
}
