import Foundation

/// One conversation with a connected adapter: links to the car, then streams until something fails.
///
/// The adapter shares a limited number of values a second between all sensors (~10 at 50 ms), so a window of 15 seconds streams the important ones plus a few of
/// the others, which take turns. Transmission temperature, tires and trouble codes can only be read between windows.
@MainActor
public final class Session {
    public enum Failure: Error, Equatable { case wrongAdapter, carNotAnswering, stalled, linkLost }

    public enum Event {
        case value(Readout, Double)
        case tire(Wheel, psi: Double)
        case engineStatus(EngineStatus)
        case scanProgress(String)
        case scanned([ModuleReport])
        /// One setting of the speed test: values a second in total.
        case speed(interval: UInt8, rate: Double)
        case speedTested(best: UInt8)
    }

    public struct Timing {
        public var window: Duration = .seconds(15)
        public var focusWindow: Duration = .seconds(60)
        public var firstService: Duration = .seconds(20)
        public var serviceEvery: Duration = .seconds(5 * 60)
        /// The tire sensors sleep until the car has been driven, so ask again sooner.
        public var tiresAsleep: Duration = .seconds(2 * 60)
        /// A service read this late no longer waits for a stop.
        public var overdue: Duration = .seconds(10 * 60)
        public var stall: Duration = .seconds(10)
        public var poll: Duration = .seconds(1)
        public var speedWarmUp: Duration = .seconds(1)
        public var speedTrial: Duration = .seconds(10)
        public init() {}
    }

    /// Streamed all the time, besides the ones trips and gear need.
    public var favorites: [Readout] = []
    /// Streams only what the run timers need, so speed updates about twice as often.
    public var focus = false { didSet { if focus != oldValue { windowEnd = ContinuousClock.now } } }
    /// While true (a timed run), the stream isn't interrupted.
    public var isBusy: () -> Bool = { false }

    private static let essential: [Readout] = [.rpm, .speed, .maf]
    private static let focused: [Readout] = [.rpm, .speed, .maf, .throttle]
    private static let othersPerWindow = 4
    /// Only 50 and 100 ms were ever seen working, so the faster ones are used only after `requestSpeedTest`.
    static let intervals: [UInt8] = [50, 30, 20, 10]

    private let write: ([UInt8]) -> Void
    private let onEvent: (Event) -> Void
    private let timing: Timing
    private var parser = FrameParser()
    private var waiting: (id: Int, accepts: (Frame) -> Bool, reply: CheckedContinuation<Frame?, Never>)?
    private var requests = 0
    private var closed = false
    private var lastValue = ContinuousClock.now
    private var windowEnd = ContinuousClock.now
    private var nextService = ContinuousClock.now
    private var serviceRequested = false
    private var scanRequested = false
    private var speedTestRequested = false
    private var interval: UInt8
    private var valueCount = 0
    private var changeCount = 0
    private var latest: [Readout: Double] = [:]
    private var speed = 0.0
    private var absent: Set<Module> = []

    public init(timing: Timing = Timing(), interval: UInt8 = 50, write: @escaping ([UInt8]) -> Void, onEvent: @escaping (Event) -> Void) {
        self.timing = timing
        self.interval = Self.intervals.contains(interval) ? interval : 50
        self.write = write
        self.onEvent = onEvent
    }

    // MARK: From the app

    public func received(_ bytes: [UInt8]) {
        for frame in parser.feed(bytes) {
            if let waiting, waiting.accepts(frame) {
                finish(waiting.id, frame)
            } else if !frame.isStatus, frame.code == 0x46, frame.payload.count > 2, frame.payload[0] == 0x01,
                      let readout = Readout.byPid[frame.payload[1]],
                      let value = readout.decode(Array(frame.payload[2...])) {
                lastValue = .now
                if readout == .speed { speed = value }
                valueCount += 1
                if latest[readout] != value { changeCount += 1 }
                latest[readout] = value
                onEvent(.value(readout, value))
            }
        }
    }

    /// Reads tires and transmission temperature now. Live data pauses for up to half a minute.
    public func requestService() { serviceRequested = true }

    /// Reads every module's trouble codes. Live data pauses for about a minute.
    public func requestScan() { scanRequested = true }

    /// Tries faster settings, for about 45 seconds, and keeps the best. The engine must be running.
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
        let available = Readout.allCases.filter { $0.pid.map(supported.payload.contains) ?? false }

        nextService = ContinuousClock.now + timing.firstService
        var round = 0
        var wasFocused = false
        while true {
            // In focus, every other window is a normal one, so temperatures and voltage don't go blind.
            wasFocused = focus && !wasFocused
            try await stream(Self.window(round, available: available, favorites: favorites, focused: wasFocused),
                             for: wasFocused ? timing.focusWindow : timing.window)
            if !wasFocused { round += 1 }
            if scanRequested {
                scanRequested = false
                try await scan()
            } else if speedTestRequested {
                speedTestRequested = false
                try await testSpeed(Self.focused.filter(available.contains).compactMap(\.pid))
            } else if let withTires = serviceDue {
                serviceRequested = false
                try await service(withTires: withTires)
            }
        }
    }

    /// The readouts for one window: the favorites, plus the next few of the others.
    static func window(_ round: Int, available: [Readout], favorites: [Readout], focused: Bool) -> [Readout] {
        if focused { return Self.focused.filter(available.contains) }
        let always = available.filter { essential.contains($0) || favorites.contains($0) }
        let others = available.filter { !always.contains($0) }
        let turn = (0..<min(othersPerWindow, others.count)).map { others[(round * othersPerWindow + $0) % others.count] }
        return always + turn
    }

    private func stream(_ readouts: [Readout], for duration: Duration) async throws {
        _ = try await ask(.clearPids)
        guard try await ask(.setPids(readouts.compactMap(\.pid), interval: interval))?.isOK == true, try await ask(.stream(true))?.isOK == true
        else { throw Failure.carNotAnswering }
        lastValue = .now
        windowEnd = ContinuousClock.now + duration
        while isBusy() || (ContinuousClock.now < windowEnd && !scanRequested && !speedTestRequested && serviceDue == nil) {
            try await Task.sleep(for: timing.poll)
            if closed { throw Failure.linkLost }
            if ContinuousClock.now - lastValue > timing.stall { throw Failure.stalled }
        }
        _ = try await ask(.stream(false))
    }

    /// Nil = not now, true = with tires, false = without them because the car is moving.
    private var serviceDue: Bool? {
        if serviceRequested { return true }
        let now = ContinuousClock.now
        guard now >= nextService else { return nil }
        let stopped = speed < 2
        // On the performance page a stop is probably the start of a run.
        if stopped && !focus { return true }
        return now >= nextService + timing.overdue ? stopped : nil
    }

    private func service(withTires: Bool) async throws {
        if let raw = try await serviceValue(.transTemp) { onEvent(.value(.trans, Readout.fahrenheit(raw / 16))) }
        var gotTire = false
        if withTires {
            for wheel in Wheel.allCases {
                if let raw = try await serviceValue(wheel.item), raw > 0 {
                    gotTire = true
                    onEvent(.tire(wheel, psi: raw / 20))
                }
            }
        }
        try await readEngineStatus()
        nextService = ContinuousClock.now + (withTires && !gotTire ? timing.tiresAsleep : timing.serviceEvery)
    }

    private func testSpeed(_ pids: [UInt8]) async throws {
        var best = (interval: UInt8(50), rate: 0.0, changes: 0.0)
        for candidate in Self.intervals {
            _ = try await ask(.clearPids)
            guard try await ask(.setPids(pids, interval: candidate))?.isOK == true, try await ask(.stream(true))?.isOK == true else { continue }
            try await Task.sleep(for: timing.speedWarmUp)
            let start = ContinuousClock.now
            valueCount = 0
            changeCount = 0
            try await Task.sleep(for: timing.speedTrial)
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            let rate = Double(valueCount) / seconds, changes = Double(changeCount) / seconds
            _ = try await ask(.stream(false))
            onEvent(.speed(interval: candidate, rate: rate))
            // More values only help if they're new ones: the adapter could just repeat the last reading.
            if rate > best.rate * 1.1, changes > best.changes * 1.1 { best = (candidate, rate, changes) }
        }
        interval = best.interval
        onEvent(.speedTested(best: interval))
    }

    private func readEngineStatus() async throws {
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
    private func ask(_ command: Command, timeout: Duration = .seconds(3), accepts: ((Frame) -> Bool)? = nil) async throws -> Frame? {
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
