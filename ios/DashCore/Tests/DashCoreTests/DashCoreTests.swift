import XCTest
@testable import DashCore

/// Frames copied from Bluetooth captures of the HT500 connected to the car.
final class ProtocolTests: XCTestCase {
    private func hex(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }

    func testCommandsMatchCapture() {
        XCTAssertEqual(Command.version.bytes, hex("AD E1 00 8E"))
        XCTAssertEqual(Command.linkAdapter.bytes, hex("AD 47 00 F4"))
        XCTAssertEqual(Command.linkCar.bytes, hex("AD 48 00 F5"))
        XCTAssertEqual(Command.supportedPids.bytes, hex("AD 41 00 EE"))
        XCTAssertEqual(Command.clearPids.bytes, hex("AD 43 00 F0"))
        XCTAssertEqual(Command.setPids([0x13]).bytes, hex("AD 42 04 32 00 01 13 39"))
        XCTAssertEqual(Command.readOnce.bytes, hex("AD 45 00 F2"))
        XCTAssertEqual(Command.stream(true).bytes, hex("AD 46 01 01 F5"))
        XCTAssertEqual(Command.stream(false).bytes, hex("AD 46 01 00 F4"))
        XCTAssertEqual(Command.findService(.leftFront).bytes, hex("AD 61 02 2F 04 43"))
        XCTAssertEqual(Command.readService(handle: [0xE7, 0x07]).bytes, hex("AD 62 02 E7 07 FF"))
        XCTAssertEqual(Command.moduleList.bytes, hex("AD 80 0C 04 00 00 00 65 00 00 00 04 00 03 00 A9"))
        XCTAssertEqual(Command.moduleCodes(.steering).bytes, hex("AD 80 0F 04 00 00 00 65 00 00 00 04 00 05 50 00 FF FF FC"))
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
        XCTAssertEqual(Readout.evapPressure.decode([0xFF, 0xF0])!, -4)
        XCTAssertEqual(Readout.lambda1.decode([0x80, 0x00, 0x12, 0x34])!, 1)
        XCTAssertNil(Readout.rpm.decode([0x0A]))
        XCTAssertNil(Readout.trans.decode([1]))
        XCTAssertEqual(Readout.rpm.text(1648.4), "1648")
        XCTAssertEqual(Readout.heading.text(350), "N")
        XCTAssertEqual(Readout.fuelSystem.text(2), "Closed")
    }

    func testTroubleCodes() {
        let padding = [UInt8](repeating: 0, count: 230)
        let steering = ModuleReport(hex("00 01 00 00 AA FF FF 50 00 FF 3C 00 38 07 00 00 26 00 04 F0 03 16 48 11 C4 01 68 08 11") + padding)!
        XCTAssertEqual(steering.module, .steering)
        XCTAssertEqual(steering.codes.map(\.code), ["U3003", "U0401"])
        XCTAssertEqual(steering.codes[0].state, "Stored earlier")
        XCTAssertEqual(ModuleReport(hex("00 01 00 00 AA FF FF 02 00 02 3C 00 68 07 00 00 26 00 04 91 E8 16 08 11") + padding)!.codes.map(\.code), ["B11E8"])
        XCTAssertEqual(ModuleReport(hex("00 01 00 00 AA FF FF 01 00 10 3C 00 E8 07 00 00 26 00 04") + padding)!.codes, [])
        XCTAssertNil(ModuleReport(hex("02 00 00 00 11 00 00")))
    }

    func testEngineStatus() {
        let status = EngineStatus(hex("00 07 E5 00"))!   // this car
        XCTAssertFalse(status.lightOn)
        XCTAssertEqual(status.monitors.map(\.name), ["Misfire", "Fuel system", "Components", "Catalyst", "EVAP", "O2 sensor", "O2 sensor heater", "EGR / VVT"])
        XCTAssertTrue(status.monitors.allSatisfy(\.isComplete))
        let bad = EngineStatus(hex("82 07 E5 04"))!
        XCTAssertTrue(bad.lightOn)
        XCTAssertEqual(bad.codeCount, 2)
        XCTAssertEqual(bad.monitors.filter { !$0.isComplete }.map(\.name), ["EVAP"])
    }

    func testOnlyWhatIsShownIsAskedFor() {
        XCTAssertEqual(Readout.demand(for: []), [:])
        XCTAssertEqual(Readout.demand(for: [.rpm, .coolant, .trans, .volts]), [.rpm: 0, .coolant: 10, .trans: 10, .volts: 5])
        XCTAssertEqual(Readout.demand(for: [.gear, .range, .heading]), [.rpm: 0, .speed: 0, .fuel: 30])
        XCTAssertEqual(Readout.demand(for: [.mpgDrive, .speed]), [.speed: 0, .rpm: 4, .maf: 4])
        XCTAssertEqual(Readout.demand(for: [.volts], recording: true), [.rpm: 4, .speed: 4, .maf: 4, .volts: 5, .coolant: 30, .fuel: 30])
    }

    @MainActor func testSlowSensorsOnlyJoinWhenDue() {
        let available = Readout.allCases.filter { $0.pid != nil }
        let demand: [Readout: TimeInterval] = [.rpm: 0, .speed: 0, .volts: 5, .coolant: 10, .fuel: 30]
        var askedAt: [Readout: TimeInterval] = [:]
        var counts: [Readout: Int] = [:]
        var changes = 0
        var before: [Readout] = []
        for step in 0..<300 {   // a minute at 5 requests a second
            let list = Session.nextList(demand, available: available, askedAt: askedAt, now: Double(step) / 5)
            for r in list { askedAt[r] = Double(step) / 5; counts[r, default: 0] += 1 }
            if list != before { changes += 1 }
            before = list
        }
        XCTAssertEqual(counts[.rpm], 300)
        XCTAssertEqual(counts[.speed], 300)
        XCTAssertEqual(counts[.volts], 12)
        XCTAssertTrue((6...10).contains(counts[.coolant]!), "\(counts)")
        XCTAssertTrue((2...4).contains(counts[.fuel]!), "\(counts)")
        XCTAssertEqual(changes, 24)   // the slow ones share their list changes
        XCTAssertEqual(Set(counts.keys), Set(demand.keys))
        XCTAssertEqual(Session.nextList(demand, available: available, askedAt: [:], now: 0, isBusy: true), [.rpm, .speed])
        XCTAssertEqual(Session.nextList([:], available: available, askedAt: [:], now: 0), [.rpm])
    }

    @MainActor func testBigPagesTakeTurnsAndEveryListFitsOneWrite() {
        let available = Readout.allCases.filter { $0.pid != nil }
        for demand in [Readout.demand(for: Set(Readout.allCases)), Dictionary(uniqueKeysWithValues: available.map { ($0, 10) })] {
            var askedAt: [Readout: TimeInterval] = [:]
            for step in 1...12 {
                let list = Session.nextList(demand, available: available, askedAt: askedAt, now: Double(step))
                XCTAssertEqual(Set(list).count, list.count)   // the adapter drops duplicates
                XCTAssertLessThanOrEqual(Command.setPids(list.compactMap(\.pid)).bytes.count, 20)
                for r in list { askedAt[r] = Double(step) }
            }
            XCTAssertEqual(Set(askedAt.keys), Set(available))
        }
    }

    /// Answers like the adapter did in the captures.
    @MainActor private final class FakeAdapter {
        var session: Session!
        var sent: [UInt8] = []
        var carAnswers = true
        var pids: [UInt8] = []
        var lists: [[UInt8]] = []
        var stream: Task<Void, Never>?
        var interval: UInt8 = 0
        var reading: UInt8 = 0
        /// Whether asking for a list gives every sensor on it, or only the first.
        var answersWholeList = true
        let hex: (String) -> [UInt8]
        init(hex: @escaping (String) -> [UInt8]) { self.hex = hex }

        private func frame(_ code: UInt8, _ payload: [UInt8]) -> [UInt8] {
            let body = [0xDA, code, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)] + payload
            return body + [checksum(body)]
        }

        private func value(_ pid: UInt8) -> [UInt8] {
            reading &+= 1
            let data: [UInt8] = pid == 0x0C ? [0x0A, reading] : pid == 0x05 ? [0x71] : [0, 0]
            return frame(0x46, [0x01, pid] + data)
        }

        /// Like the real one: goes round the list with a pause after each round.
        private func keepStreaming() {
            stream = Task {
                while true {
                    for pid in pids {
                        try? await Task.sleep(for: .milliseconds(Int(interval) / 5))
                        if Task.isCancelled { return }
                        session.received(value(pid))
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }

        func write(_ bytes: [UInt8]) {
            sent.append(bytes[1])
            var reply: [UInt8]
            switch bytes[1] {
            case 0xE1: reply = hex("DD E2 02 00 C1 00 82")
            case 0x47: reply = hex("DD 48 02 00 C1 00 E8")
            case 0x48: reply = hex(carAnswers ? "DD 49 02 00 C1 00 E9" : "DD 49 02 00 C2 05 EF")
            case 0x41: reply = hex("DA 42 28 00 01 03 04 05 06 07 08 09 0C 0D 0E 0F 10 11 13 15 19 1C 1F 21 2E 2F 30 31 32 33 34 38 3C 3D 41 42 43 44 45 46 47 49 4A 4C 26")
            case 0x43: reply = hex("DD 44 02 00 C1 00 E4")
            case 0x42: pids = Array(bytes[6..<(3 + Int(bytes[2]))]); lists.append(pids); interval = bytes[3]; reply = hex("DD 43 02 00 C1 00 E3")
            case 0x45 where pids == [0x01]: reply = frame(0x46, [0x01, 0x01] + hex("81 07 E5 00"))
            case 0x45: reply = pids.prefix(answersWholeList ? pids.count : 1).flatMap { value($0) }
            case 0x46:
                reply = hex("DD 47 02 00 C1 00 E7")
                stream?.cancel()
                if bytes[3] == 1 { keepStreaming() }
            case 0x61 where bytes[3] == 0x2B: reply = hex("DA 62 02 00 5B 04 9D")
            case 0x61 where bytes[3] == 0x2F: reply = frame(0x62, [0xE7, 0x07])
            case 0x61: reply = hex("DD 62 02 00 C2 05 08")
            case 0x62 where bytes[3] == 0x5B: reply = hex("DA 63 0A 00 5B 04 00 00 00 00 00 4C 94 40 C6")
            case 0x62: reply = hex("DA 63 0A 00 E7 07 00 00 00 00 00 58 86 40 53")
            case 0x80 where bytes[2] == 12: reply = frame(0x81, hex("4C 00 00 00 AA 03 01 00 01 FF FF 10 00 01 FF FF 02 00 01 FF FF"))
            case 0x80 where bytes[14] == 0x10: reply = frame(0x81, hex("02 00 00 00 11 00 00"))
            case 0x80:
                let codes = bytes[14] == 0x02 ? "91 E8 16 08 11" : ""
                let report = { (id: UInt8) in self.frame(0x81, self.hex("00 01 00 00 AA FF FF") + [id] + self.hex("00 02 3C 00 68 07 00 00 26 00 04 " + codes) + [UInt8](repeating: 0, count: 230)) }
                // A late duplicate from the engine arrives first and must not be taken for the brakes' answer.
                reply = (bytes[14] == 0x02 ? report(0x01) : []) + report(bytes[14])
            default: XCTFail("unexpected command \(bytes)"); return
            }
            let data = reply
            Task { self.session.received(data) }
        }
    }

    @MainActor private func play(_ adapter: FakeAdapter, asks: Bool = true, scan: Bool = false) async -> (Error?, [Session.Event]) {
        var events: [Session.Event] = []
        var gotTrans = false
        var timing = Session.Timing()
        timing.firstService = .milliseconds(100)
        timing.stall = .milliseconds(300)
        timing.poll = .milliseconds(5)
        adapter.session = Session(timing: timing, asks: asks, write: adapter.write) { event in
            events.append(event)
            if case .scanned = event { adapter.session.close() }
            if case .value(.trans, _) = event { gotTrans = true }
            if !scan, gotTrans, case .engineStatus = event { adapter.session.close() }
        }
        adapter.session.demand = Readout.demand(for: [.rpm, .coolant, .trans])
        adapter.session.wantsTires = true
        if scan { adapter.session.requestScan() }
        defer { adapter.stream?.cancel() }
        do { try await adapter.session.run() } catch { return (error, events) }
        return (nil, events)
    }

    @MainActor func testSessionReadsLiveValuesTiresAndEngineLight() async {
        for asks in [true, false] { await checkLiveValuesTiresAndEngineLight(asks: asks) }
    }

    @MainActor private func checkLiveValuesTiresAndEngineLight(asks: Bool) async {
        let adapter = FakeAdapter(hex: hex)
        let (error, events) = await play(adapter, asks: asks)
        XCTAssertEqual(error as? Session.Failure, .linkLost)
        XCTAssertEqual(adapter.lists.first { $0 != [0x01] }, [0x0C, 0x05])   // nothing but what was asked for
        var values: [Readout: Double] = [:]
        var tires: [Wheel: Double] = [:]
        var light: Bool?
        for event in events {
            switch event {
            case .value(let r, let v): values[r] = v
            case .tire(let w, let psi): tires[w] = psi
            case .engineStatus(let s): light = s.lightOn
            default: break
            }
        }
        XCTAssertEqual(values[.rpm]!, 672, accuracy: 32)
        XCTAssertEqual(values[.coolant]!, 163.4, accuracy: 0.01)
        XCTAssertEqual(values[.trans]!, 178.14, accuracy: 0.01)   // what the official app showed for these bytes
        XCTAssertEqual(tires, [.leftFront: 35.75])                // the sleeping sensors are left out, not zero
        XCTAssertEqual(light, true)
    }

    @MainActor func testScanReadsEveryModule() async {
        let (_, events) = await play(FakeAdapter(hex: hex), scan: true)
        guard case .scanned(let reports)? = events.last else { return XCTFail("no scan result") }
        XCTAssertEqual(reports.map(\.module), [.engine, .brakes])   // module 10 isn't fitted
        XCTAssertEqual(reports.map { $0.codes.map(\.code) }, [[], ["B11E8"]])
    }

    /// On the first drive both ways of reading are compared, and the better one is used from then on.
    @MainActor func testPicksTheFasterWayOfReading() async {
        for answersWholeList in [true, false] {
            let adapter = FakeAdapter(hex: hex)
            adapter.answersWholeList = answersWholeList
            var timing = Session.Timing()
            timing.poll = .milliseconds(5)
            timing.speedWarmUp = .milliseconds(50)
            timing.speedTrial = .milliseconds(700)
            var chosen: Bool?
            var rates: [String] = []
            var after = 0
            adapter.session = Session(timing: timing, write: adapter.write) { event in
                switch event {
                case .speed(let interval, let rate): rates.append("\(interval ?? 0): \(rate)")
                case .speedTested(_, let asks): chosen = asks
                case .value where chosen != nil:
                    after += 1
                    if after == 20 { adapter.session.close() }
                default: break
                }
            }
            adapter.session.demand = [.rpm: 0, .speed: 0, .volts: 5]
            do { try await adapter.session.run() } catch { XCTAssertEqual(error as? Session.Failure, .linkLost) }
            adapter.stream?.cancel()
            XCTAssertEqual(chosen, answersWholeList, "\(rates)")
            XCTAssertEqual(rates.count, 2)
        }
    }

    @MainActor func testSessionReportsIgnitionOffAndLostLink() async {
        let off = FakeAdapter(hex: hex)
        off.carAnswers = false
        let (error, _) = await play(off)
        XCTAssertEqual(error as? Session.Failure, .carNotAnswering)

        let lost = Session(write: { _ in }, onEvent: { _ in })
        Task { lost.close() }
        do { try await lost.run() } catch { XCTAssertEqual(error as? Session.Failure, .linkLost) }
    }
}

final class TripTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_000_000)

    /// Drives at a steady speed and airflow. Returns the end time.
    @discardableResult
    private func drive(_ book: inout TripBook, from: Date, minutes: Int, mph: Double, gph: Double, fuel: Double? = nil) -> Date {
        let maf = gph / TripBook().fuelRate(maf: 1)
        var now = from
        for _ in 0..<(minutes * 60) { now += 1; book.add(at: now, seconds: 1, mph: mph, maf: maf, rpm: 1800, fuel: fuel) }
        return now
    }

    func testTotalsDrivesAndSaving() throws {
        var book = TripBook()
        var now = drive(&book, from: start, minutes: 30, mph: 40, gph: 2)
        XCTAssertEqual(book.drive.miles, 20, accuracy: 0.01)
        XCTAssertEqual(book.drive.mpg!, 20, accuracy: 0.01)
        XCTAssertEqual(book.drive.averageMph!, 40, accuracy: 0.1)
        now = drive(&book, from: now + 5 * 60, minutes: 1, mph: 60, gph: 2)   // a short stop is the same drive
        XCTAssertTrue(book.history.isEmpty)
        drive(&book, from: now + 11 * 60, minutes: 1, mph: 60, gph: 2)
        XCTAssertEqual(book.history.count, 1)
        XCTAssertEqual(book.history[0].miles, 21, accuracy: 0.05)
        XCTAssertEqual(book.tripA.miles, 22, accuracy: 0.05)
        XCTAssertEqual(try JSONDecoder().decode(TripBook.self, from: JSONEncoder().encode(book)), book)
    }

    func testFillUpAndCalibration() {
        var book = TripBook()
        var now = drive(&book, from: start, minutes: 100, mph: 40, gph: 2.5, fuel: 30)   // 4.17 gal estimated
        now = drive(&book, from: now, minutes: 1, mph: 40, gph: 2.5, fuel: 50)           // sloshing isn't a fill-up
        XCTAssertGreaterThan(book.tank.miles, 60)
        now = drive(&book, from: now, minutes: 1, mph: 0, gph: 0.3, fuel: 30)
        now = drive(&book, from: now, minutes: 1, mph: 0, gph: 0.3, fuel: 95)
        XCTAssertLessThan(book.tank.miles, 0.1)
        drive(&book, from: now, minutes: 5, mph: 40, gph: 2.5)
        let estimated = 2.5 * 101 / 60 + 0.3 / 60
        _ = book.filledUp(gallons: estimated * 1.1)   // belongs to the tank before the detected fill-up
        XCTAssertEqual(book.calibration, 1.1, accuracy: 0.005)
        _ = book.filledUp(gallons: 3)                 // too soon to compare
        XCTAssertEqual(book.calibration, 1.1, accuracy: 0.005)
    }

    func testRange() {
        var book = TripBook()
        drive(&book, from: start, minutes: 10, mph: 60, gph: 3)
        XCTAssertNil(book.range(fuel: 50))   // too little driven
        drive(&book, from: start + 600, minutes: 20, mph: 60, gph: 3)
        XCTAssertEqual(book.range(fuel: 50)!, 160, accuracy: 0.5)   // 8 gallons at 20 mpg
        XCTAssertNil(book.range(fuel: nil))
    }
}

final class PerformanceTests: XCTestCase {
    /// Real speeds (ms : km/h) from the car: crawl, 3 s without data, full throttle to 131 km/h, lift.
    private let pull = "678:5 1533:5 2296:4 3058:3 3823:3 4585:3 5347:3 6134:5 6966:8 7733:8 8490:7 9258:7 10015:7 10783:7 11540:7 12308:7 13066:7 13858:7 14590:4 17690:32 18449:44 19250:57 20031:68 20810:76 21578:83 22335:91 23174:99 23890:106 24724:114 25477:121 26250:127 27055:131 27872:129 28645:128 29425:127 30236:124 31018:123 31760:120 32570:118"

    func testRealPullReadsRealisticGAndClaimsNoTimeAcrossAGap() {
        var timer = RunTimer()
        var most = 0.0, least = 0.0
        for pair in pull.split(separator: " ") {
            let p = pair.split(separator: ":").map { Double($0)! }
            timer.add(mph: p[1] / 1.609344, at: p[0] / 1000)
            most = max(most, timer.acceleration)
            least = min(least, timer.acceleration)
        }
        XCTAssertTrue((0.35...0.6).contains(most), "\(most)")
        XCTAssertTrue((-0.3...0).contains(least), "\(least)")
        XCTAssertNil(timer.zeroTo60)
        XCTAssertNil(timer.fiveTo60)
    }

    /// A steady 10 mph/s launch, whatever moment between two readings it starts at.
    func testLaunchTimesDoNotDependOnSampling() {
        for phase in 0..<8 {
            var timer = RunTimer()
            let go = Double(phase) * 0.095
            var now = -3.04
            while now <= go { timer.add(mph: 0, at: now); now += 0.76 }
            let tolerance = (now - go) * 10 >= 1.86 ? 0.03 : 0.39
            while timer.zeroTo60 == nil, now < 10 { timer.add(mph: (now - go) * 10, at: now); now += 0.76 }
            XCTAssertEqual(timer.zeroTo60 ?? 0, 6, accuracy: tolerance, "phase \(phase)")
            XCTAssertEqual(timer.zeroTo30 ?? 0, 3, accuracy: tolerance, "phase \(phase)")
            XCTAssertEqual(timer.bestZeroTo60, timer.zeroTo60)
        }
    }

    func testBrakingRollingAndQuarterMile() {
        var timer = RunTimer()
        for i in 0...5 { timer.add(mph: 0, at: Double(i) * 0.1) }
        for i in 1...200 { timer.add(mph: min(Double(i), 120), at: 0.5 + Double(i) * 0.1) }   // 10 mph/s to 120, then steady
        // 12 s to 120 mph covers 0.2 mi; the other 0.05 mi at 120 mph take 1.5 s.
        XCTAssertEqual(timer.quarterMile ?? 0, 13.5, accuracy: 0.15)
        XCTAssertFalse(timer.isRunning)
        for i in 1...60 { timer.add(mph: 120 - Double(i) * 2, at: 20.5 + Double(i) * 0.1) }
        XCTAssertEqual(timer.sixtyToZero ?? 0, 3, accuracy: 0.15)

        timer = RunTimer()
        for i in 0..<5 { timer.add(mph: 3, at: Double(i) * 0.76) }
        for i in 1...9 { timer.add(mph: min(3 + Double(i) * 7.6, 70), at: 3.04 + Double(i) * 0.76) }
        XCTAssertEqual(timer.fiveTo60 ?? 0, 5.5, accuracy: 0.1)
        XCTAssertNil(timer.zeroTo60)

        timer = RunTimer()   // an ordinary pull-away
        for (i, v) in [0, 0, 4, 10, 16, 22, 25, 25, 22, 19].enumerated() { timer.add(mph: Double(v), at: Double(i) * 0.76) }
        XCTAssertFalse(timer.isRunning)
        XCTAssertNil(timer.zeroTo30)
    }

    /// Phone tilted in a mount: accelerating pushes along one axis, a right turn along another.
    func testGMeterLearnsHowThePhoneIsMounted() {
        var meter = GMeter()
        let down = SIMD3(0, -0.8, -0.6), ahead = SIMD3(0, 0.6, -0.8)
        let right = SIMD3(1.0, 0, 0)   // ahead × up
        for _ in 0..<40 { meter.add(user: ahead * 0.3, gravity: down, carAcceleration: 0.3) }
        XCTAssertTrue(meter.isReady)
        XCTAssertEqual(meter.forward, 0.3, accuracy: 0.01)
        for _ in 0..<40 { meter.add(user: right * 0.5 + down * 0.2, gravity: down, carAcceleration: 0) }
        XCTAssertEqual(meter.sideways, 0.5, accuracy: 0.01)
        XCTAssertEqual(meter.forward, 0, accuracy: 0.01)
    }

    func testGears() {
        var gears = GearEstimator()
        // rpm and km/h pairs seen in the car
        for (gear, rpm, kmh) in [(1, 1900.0, 20.0), (2, 1470, 30), (3, 1600, 50), (4, 1680, 70), (5, 1800, 100), (6, 1740, 120)] {
            XCTAssertEqual(gears.match(rpm: rpm, mph: kmh / 1.609344), gear)
        }
        XCTAssertNil(gears.match(rpm: 2600, mph: 60 / 1.609344))   // between second and third
        XCTAssertNil(gears.update(rpm: 800, mph: 0))
        _ = gears.update(rpm: 850, mph: 47 / 1.609344)
        XCTAssertEqual(gears.update(rpm: 850, mph: 47 / 1.609344), 5)
        XCTAssertNil(gears.update(rpm: 797, mph: 20 / 1.609344))   // slowing down: fifth is gone
    }
}

final class CarStateTests: XCTestCase {
    /// DashTest on the Android side parses exactly these lines.
    func testDashboardLines() throws {
        func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
        XCTAssertEqual(text(HeadUnitLine.values([.rpm: 1648.25, .heading: 90, .maf: .nan])), #"{"values":{"heading":"E","rpm":1648.25}}"# + "\n")
        XCTAssertEqual(text(HeadUnitLine.page("car", [PanelSection("Codes", [["P0456", "EVAP"]], action: .scan, button: "Scan")])),
                       #"{"page":"car","sections":[{"action":"scan","button":"Scan","rows":[["P0456","EVAP"]],"title":"Codes"}]}"# + "\n")
        XCTAssertEqual(text(HeadUnitLine.status("Live", live: true, warnings: ["Engine hot"])), #"{"live":true,"status":"Live","warnings":["Engine hot"]}"# + "\n")
        XCTAssertTrue(text(HeadUnitLine.catalog()).contains(#"{"decimals":0,"group":"Driving","id":"rpm","maxAge":5,"name":"RPM","unit":"rpm"}"#))
        let object = try JSONSerialization.jsonObject(with: HeadUnitLine.catalog()) as? [String: [Any]]
        XCTAssertEqual(object?["catalog"]?.count, Readout.allCases.count)
    }

    func testWarnings() {
        let now = Date.now
        func check(_ values: [Readout: Double], tire: Double = 35, age: TimeInterval = 60) -> [String] {
            Warnings.check(value: { values[$0] }, tires: [.leftFront: TireReading(psi: tire, at: now - age)], engineLight: false, now: now).map(\.id)
        }
        XCTAssertEqual(check([.coolant: 200, .volts: 14.2, .rpm: 700, .fuel: 50, .trans: 180]), [])
        XCTAssertEqual(check([.coolant: 236]), ["coolant"])
        XCTAssertEqual(check([.volts: 12.1, .rpm: 700]), ["notCharging"])
        XCTAssertEqual(check([.volts: 12.1]), [])   // engine off
        XCTAssertEqual(check([:], tire: 22), ["tire"])
        XCTAssertEqual(check([:], tire: 22, age: 3 * 24 * 3600), [])

        var filter = WarningFilter()
        let hot = [Warning(id: "coolant", title: "", detail: "")]
        XCTAssertEqual(filter.update(hot, now: now), [])
        XCTAssertEqual(filter.update(hot, now: now + 3), hot)
        XCTAssertEqual(filter.update([], now: now + 4), [])
        XCTAssertEqual(filter.update(hot, now: now + 5), [])
    }

    func testHeadUnitMessages() {
        // Exactly what StateServerTest expects the Android app to send.
        let line = #"{"climate":{"ac":true,"recirculation":false,"fan":7,"setF":409.0,"frontDefrost":true,"rearDefrost":true},"age":12}"#
        let message = HeadUnitMessage(line: Data(line.utf8))
        XCTAssertEqual(message?.climate, ClimateState(ac: true, recirculation: false, fan: 7, setF: 409, frontDefrost: true, rearDefrost: true))
        XCTAssertEqual(message?.climate?.temperature, "HI")
        XCTAssertEqual(message?.age, 12)
        XCTAssertNil(HeadUnitMessage(line: Data(#"{"climate":null}"#.utf8))?.climate)
        XCTAssertNil(HeadUnitMessage(line: Data("nonsense".utf8)))
        // The dashboard is in front. Exactly what StateServerTest expects.
        let watching = HeadUnitMessage(line: Data(#"{"climate":null,"watching":{"page":"drive","ids":["rpm","speed","unknown"]}}"#.utf8))?.watching
        XCTAssertEqual(watching?.page, "drive")
        XCTAssertEqual(watching?.readouts, [.rpm, .speed])
        XCTAssertEqual(HeadUnitMessage(line: Data(#"{"action":"scan"}"#.utf8))?.action, .scan)
        XCTAssertNil(HeadUnitMessage(line: Data(#"{"action":"erase"}"#.utf8)))
        XCTAssertEqual(HeadUnit.address(phone: 0xC0A8_2B17, mask: 0xFFFF_FF00), "192.168.43.1")
        XCTAssertNil(HeadUnit.address(phone: 0xC0A8_2B01, mask: 0xFFFF_FF00))
    }
}
