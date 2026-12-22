import Foundation

/// One conversation with a connected adapter: links to the car, then reads what the screens show until something fails.
///
/// The adapter reads one sensor at a time, so only what is on screen is asked for (`demand`). There are two ways to read:
/// - Asking: request the list once, again and again. The list can change between requests, so slow values such as
///   temperatures only join in now and then and the fast ones keep the speed.
/// - Streaming: the adapter repeats the list by itself, but pauses ~0.3 s after each round, and changing the list costs
///   about a second. So everything on screen stays in one list.
/// Which one is faster on this adapter is measured once, on the first drive.
@MainActor
public final class Session {
    public enum Failure: Error, Equatable { case wrongAdapter, carNotAnswering, stalled, linkLost }

    public enum Event {
        case value(Readout, Double)
        case tire(Wheel, psi: Double)
        case engineStatus(EngineStatus)
        case scanProgress(String)
        case scanned([ModuleReport])
        /// One way of reading in the speed test, in values a second. `interval` is nil for asking.
        case speed(interval: UInt8?, rate: Double)
        case speedTested(interval: UInt8, asks: Bool)
    }

    public struct Timing {
        /// How long a streamed list runs if there are more sensors on screen than fit in it.
        public var window: Duration = .seconds(15)
        public var firstService: Duration = .seconds(20)
        public var serviceEvery: Duration = .seconds(5 * 60)
        /// The tire sensors sleep until the car has been driven, so ask again sooner.
        public var tiresAsleep: Duration = .seconds(2 * 60)
        /// A service read this late no longer waits for a stop.
        public var overdue: Duration = .seconds(10 * 60)
        public var stall: Duration = .seconds(10)
        public var poll: Duration = .milliseconds(100)
        public var speedWarmUp: Duration = .seconds(1)
        public var speedTrial: Duration = .seconds(6)
        /// Between requests when nothing on screen comes from the adapter. They only check that the car still answers.
        public var idle: Duration = .seconds(1)
        public init() {}
    }

    /// What to read and how often, in seconds; 0 = as often as possible. `Readout.demand(for:)` makes it.
    public var demand: [Readout: TimeInterval] = [:] { didSet { if demand != oldValue { silent = [:] } } }
    /// The tire pressures are on screen.
    public var wantsTires = false
    /// While true (a timed run), nothing slow is read.
    public var isBusy: () -> Bool = { false }

    /// The list has to fit one Bluetooth write of 20 bytes.
    static let maxList = 13
    private static let maxSlow = 6
    /// The adapter was tried in the car down to 10 ms; below 30 it doesn't get faster.
    static let intervals: [UInt8] = [50, 30]

    private let write: ([UInt8]) -> Void
    private let onEvent: (Event) -> Void
    private let timing: Timing
    private var parser = FrameParser()
    private var waiting: (id: Int, accepts: @MainActor (Frame) -> Bool, reply: CheckedContinuation<Frame?, Never>)?
    private var requests = 0
    private var closed = false
    private var lastValue = ContinuousClock.now
    private let started = ContinuousClock.now
    private var nextTrans = ContinuousClock.now
    private var nextTires = ContinuousClock.now
    private var serviceRequested = false
    private var scanRequested = false
    private var speedTestRequested = false
    private var interval: UInt8
    /// Nil until it was measured.
    private var asks: Bool?
    private var available: [Readout] = []
    /// The list the adapter has now, when asking.
    private var loaded: [Readout] = []
    private var pending: Set<Readout> = []
    private var askedAt: [Readout: TimeInterval] = [:]
    /// Sensors that didn't answer while others did, and how often in a row.
    private var silent: [Readout: Int] = [:]
    private var valueCount = 0
    private var changeCount = 0
    private var latest: [Readout: Double] = [:]
    private var speed = 0.0
    private var absent: Set<Module> = []

    public init(timing: Timing = Timing(), interval: UInt8 = 50, asks: Bool? = nil, write: @escaping ([UInt8]) -> Void, onEvent: @escaping (Event) -> Void) {
        self.timing = timing
        self.interval = Self.intervals.contains(interval) ? interval : 50
        self.asks = asks
        self.write = write
        self.onEvent = onEvent
    }

    // MARK: From the app

    public func received(_ bytes: [UInt8]) {
        for frame in parser.feed(bytes) {
            if !frame.isStatus, frame.code == 0x46, frame.payload.count > 2, frame.payload[0] == 0x01,
               let readout = Readout.byPid[frame.payload[1]],
               let value = readout.decode(Array(frame.payload[2...])) {
                lastValue = .now
                pending.remove(readout)
                if readout == .speed { speed = value }
                valueCount += 1
                if latest[readout] != value { changeCount += 1 }
                latest[readout] = value
                onEvent(.value(readout, value))
            }
            if let waiting, waiting.accepts(frame) { finish(waiting.id, frame) }
        }
    }

    /// Reads the tires now. Live data pauses for up to half a minute.
    public func requestTires() { serviceRequested = true }

    /// Reads every module's trouble codes. Live data pauses for about a minute.
    public func requestScan() { scanRequested = true }

    /// Compares the ways of reading, for about 20 seconds, and keeps the best. The engine must be running.
    public func requestSpeedTest() { speedTestRequested = true }

    /// Ends the session, for a lost link or because the user stopped.
    public func close() {
        closed = true
        if let waiting { finish(waiting.id, nil) }
    }

    // MARK: The conversation

    /// Only returns by throwing.
    public func run() async throws {
        guard try await ask(.version) != nil else { throw Failure.wrongAdapter }
        _ = try await ask(.linkAdapter)
        guard try await ask(.linkCar, timeout: .seconds(15))?.isOK == true,
              let supported = try await ask(.supportedPids, timeout: .seconds(4)), !supported.isStatus
        else { throw Failure.carNotAnswering }
        available = Readout.allCases.filter { $0.pid.map(supported.payload.contains) ?? false }

        nextTrans = ContinuousClock.now + timing.firstService
        lastValue = .now
        var round = 0
        while true {
            if closed { throw Failure.linkLost }
            if !isInterrupted {
                if asks == true { try await askOnce() } else { try await stream(round) }
                round += 1
            } else if scanRequested {
                scanRequested = false
                try await scan()
            } else if speedTestRequested {
                speedTestRequested = false
                try await compare([nil] + Self.intervals)
            } else if needsComparison {
                try await compare([nil, interval])
            } else if let due = serviceDue {
                serviceRequested = false
                try await service(trans: due.trans, tires: due.tires)
            }
        }
    }

    /// Something other than live values is next.
    private var isInterrupted: Bool {
        !isBusy() && (scanRequested || speedTestRequested || needsComparison || serviceDue != nil)
    }

    /// Only a running engine shows whether new readings arrive or old ones are repeated.
    private var needsComparison: Bool { asks == nil && latest[.rpm] ?? 0 > 400 }

    private var uptime: TimeInterval { (ContinuousClock.now - started) / .seconds(1) }

    /// The next list when asking: the fast sensors, plus the slow ones that are due. Changing the list takes ~0.1 s, so
    /// slow ones that are nearly due come along.
    static func nextList(_ demand: [Readout: TimeInterval], available: [Readout], askedAt: [Readout: TimeInterval],
                         now: TimeInterval, isBusy: Bool = false) -> [Readout] {
        func age(_ r: Readout) -> TimeInterval { askedAt[r].map { now - $0 } ?? .infinity }
        /// The ones that waited longest, but in a fixed order, so the same sensors give the same list.
        func oldest(_ list: [Readout], _ count: Int, _ lateness: (Readout) -> Double) -> [Readout] {
            guard list.count > count else { return list }
            let chosen = Set(list.sorted { lateness($0) > lateness($1) }.prefix(count))
            return list.filter(chosen.contains)
        }
        let fast = available.filter { demand[$0] == 0 }
        let slow = available.filter { demand[$0] ?? 0 > 0 }
        if fast.isEmpty { return slow.isEmpty ? available.filter { $0 == .rpm } : oldest(slow, maxList, age) }
        let late = { (r: Readout) in age(r) / demand[r]! }
        guard !isBusy, slow.contains(where: { late($0) >= 1 }) else { return oldest(fast, maxList, age) }
        let due = oldest(slow.filter { late($0) >= 0.6 }, maxSlow, late)
        return oldest(fast, maxList - due.count, age) + due
    }

    private func load(_ list: [Readout]) async throws {
        guard list != loaded else { return }
        loaded = []
        _ = try await ask(.clearPids)
        guard try await ask(.setPids(list.compactMap(\.pid), interval: interval))?.isOK == true else { throw Failure.carNotAnswering }
        loaded = list
    }

    private func askOnce() async throws {
        let readable = available.filter { silent[$0] ?? 0 < 3 }
        let list = Self.nextList(demand, available: readable, askedAt: askedAt, now: uptime, isBusy: isBusy())
        try await request(list.isEmpty ? [.rpm] : list)
        let now = uptime
        for r in list {
            askedAt[r] = now
            silent[r] = pending.contains(r) && pending.count < list.count ? (silent[r] ?? 0) + 1 : nil
        }
        if ContinuousClock.now - lastValue > timing.stall { throw Failure.stalled }
        if !available.contains(where: { demand[$0] != nil }) { try await Task.sleep(for: timing.idle) }
    }

    /// Reads the list once and returns when every sensor has answered.
    private func request(_ list: [Readout]) async throws {
        try await load(list)
        pending = Set(list)
        _ = try await ask(.readOnce, timeout: .milliseconds(400 + 120 * list.count)) { [unowned self] frame in
            // A status frame means the read failed.
            frame.code == 0x46 && (frame.isStatus || pending.isEmpty)
        }
    }

    /// Streams everything on screen until that changes or something else is next.
    private func stream(_ round: Int) async throws {
        func wanted() -> [Readout] {
            let all = available.filter { demand[$0] != nil }
            return all.isEmpty ? [.rpm] : all
        }
        let all = wanted()
        let list = all.count <= Self.maxList ? all : (0..<Self.maxList).map { all[(round * Self.maxList + $0) % all.count] }
        try await startStream(list, interval)
        let end = ContinuousClock.now + timing.window
        while !isInterrupted, wanted() == all, all.count <= Self.maxList || ContinuousClock.now < end {
            try await Task.sleep(for: timing.poll)
            if closed { throw Failure.linkLost }
            if ContinuousClock.now - lastValue > timing.stall { throw Failure.stalled }
        }
        _ = try await ask(.stream(false))
    }

    private func startStream(_ list: [Readout], _ interval: UInt8) async throws {
        loaded = []
        _ = try await ask(.clearPids)
        guard try await ask(.setPids(list.compactMap(\.pid), interval: interval))?.isOK == true, try await ask(.stream(true))?.isOK == true
        else { throw Failure.carNotAnswering }
        lastValue = .now
    }

    /// Nil = nothing now. The slow reads pause everything else, so they wait until the car stands still or the screen
    /// shows nothing fast.
    private var serviceDue: (trans: Bool, tires: Bool)? {
        if serviceRequested { return (false, true) }
        let now = ContinuousClock.now
        let isCalm = speed < 2 || !demand.values.contains(0)
        let tires = wantsTires && now >= nextTires && isCalm
        let trans = demand[.trans] != nil && now >= nextTrans && (isCalm || now >= nextTrans + timing.overdue)
        return trans || tires ? (trans, tires) : nil
    }

    private func service(trans: Bool, tires: Bool) async throws {
        if trans {
            if let raw = try await serviceValue(.transTemp) { onEvent(.value(.trans, Readout.fahrenheit(raw / 16))) }
            nextTrans = ContinuousClock.now + timing.serviceEvery
        }
        if tires {
            var gotTire = false
            for wheel in Wheel.allCases {
                if let raw = try await serviceValue(wheel.item), raw > 0 {
                    gotTire = true
                    onEvent(.tire(wheel, psi: raw / 20))
                }
            }
            nextTires = ContinuousClock.now + (gotTire ? timing.serviceEvery : timing.tiresAsleep)
        }
        try await readEngineStatus()
        lastValue = .now
    }

    /// Measures the given ways of reading with the two sensors that matter most. Nil = asking.
    private func compare(_ ways: [UInt8?]) async throws {
        let list: [Readout] = [.rpm, .speed]
        var best: (way: UInt8?, rate: Double, changes: Double)?
        for way in ways {
            if let way { try await startStream(list, way) }
            func wait(_ duration: Duration) async throws {
                let end = ContinuousClock.now + duration
                while ContinuousClock.now < end {
                    if way == nil { try await request(list) } else { try await Task.sleep(for: timing.poll) }
                }
            }
            try await wait(timing.speedWarmUp)
            let start = ContinuousClock.now
            valueCount = 0
            changeCount = 0
            try await wait(timing.speedTrial)
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            let rate = Double(valueCount) / seconds, changes = Double(changeCount) / seconds
            if way != nil { _ = try await ask(.stream(false)) }
            onEvent(.speed(interval: way, rate: rate))
            // More values only help if they're new ones: the adapter could just repeat the last reading.
            if best.map({ rate > $0.rate * 1.1 && changes > $0.changes }) ?? true { best = (way, rate, changes) }
        }
        lastValue = .now
        guard let best else { return }
        asks = best.way == nil
        if let way = best.way { interval = way }
        onEvent(.speedTested(interval: interval, asks: best.way == nil))
    }

    private func readEngineStatus() async throws {
        loaded = []
        _ = try await ask(.clearPids)
        guard try await ask(.setPids([0x01]))?.isOK == true else { return }
        let reply = try await ask(.readOnce) { !$0.isStatus && $0.code == 0x46 && $0.payload.starts(with: [0x01, 0x01]) }
        if let reply, let status = EngineStatus(Array(reply.payload.dropFirst(2))) { onEvent(.engineStatus(status)) }
    }

    private func scan() async throws {
        onEvent(.scanProgress("Reading the check-engine status"))
        try await readEngineStatus()
        let reply = try await ask(.moduleList, timeout: .seconds(6))
        let modules = (reply.flatMap { Module.list(from: $0.payload) } ?? Module.allCases).filter { !absent.contains($0) }
        var reports: [ModuleReport] = []
        for (i, module) in modules.enumerated() {
            onEvent(.scanProgress("\(module.name) (\(i + 1) of \(modules.count))"))
            // A late reply from the module before this one is skipped by checking the id.
            let answer = try await ask(.moduleCodes(module), timeout: .seconds(9)) {
                $0.code == 0x81 && ($0.payload.count <= 8 || ModuleReport($0.payload)?.module == module)
            }
            if let answer, let report = ModuleReport(answer.payload) { reports.append(report) }
            else if answer != nil { absent.insert(module) }
        }
        lastValue = .now
        onEvent(.scanned(reports))
    }

    private func serviceValue(_ item: Command.ServiceItem) async throws -> Double? {
        guard let found = try await ask(.findService(item), timeout: .seconds(20)), !found.isStatus,
              found.payload.count >= 2, found.payload.contains(where: { $0 != 0 }) else { return nil }
        let handle = Array(found.payload.prefix(2))
        guard let read = try await ask(.readService(handle: handle)), !read.isStatus,
              read.payload.count >= 10, Array(read.payload.prefix(2)) == handle else { return nil }
        // A little-endian double.
        let bits = read.payload[2..<10].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let value = Double(bitPattern: bits)
        return value.isFinite ? value : nil
    }

    /// Sends a command and waits for its answer, whose code is normally one higher. Nil if none came in time.
    private func ask(_ command: Command, timeout: Duration = .seconds(3), accepts: (@MainActor (Frame) -> Bool)? = nil) async throws -> Frame? {
        try Task.checkCancellation()
        if closed { throw Failure.linkLost }
        requests += 1
        let id = requests
        let frame = await withCheckedContinuation { reply in
            waiting = (id, accepts ?? { $0.code == command.code &+ 1 }, reply)
            Task {
                try? await Task.sleep(for: timeout)
                if waiting?.id == id { parser.reset() }
                finish(id, nil)
            }
            write(command.bytes)
        }
        if closed { throw Failure.linkLost }
        return frame
    }

    private func finish(_ id: Int, _ frame: Frame?) {
        guard let waiting, waiting.id == id else { return }
        self.waiting = nil
        waiting.reply.resume(returning: frame)
    }
}
