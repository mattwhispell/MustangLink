import Foundation

/// One conversation with a connected adapter: links to the car, then streams until something fails.
@MainActor
public final class Session {
    public enum Failure: Error, Equatable { case wrongAdapter, carNotAnswering, stalled, linkLost }

    public struct Timing {
        public var firstTrans: Duration = .seconds(20)
        public var transEvery: Duration = .seconds(5 * 60)
        public var stall: Duration = .seconds(10)
        public var poll: Duration = .seconds(1)
        public init() {}
    }

    private let write: ([UInt8]) -> Void
    private let onValue: (Readout, Double) -> Void
    private let timing: Timing
    private var parser = FrameParser()
    private var waiting: (id: Int, code: UInt8, reply: CheckedContinuation<Frame?, Never>)?
    private var requests = 0
    private var closed = false
    private var lastValue = ContinuousClock.now

    public init(timing: Timing = Timing(), write: @escaping ([UInt8]) -> Void, onValue: @escaping (Readout, Double) -> Void) {
        self.timing = timing
        self.write = write
        self.onValue = onValue
    }

    public func received(_ bytes: [UInt8]) {
        for frame in parser.feed(bytes) {
            if let waiting, waiting.code == frame.code {
                finish(waiting.id, frame)
            } else if !frame.isStatus, frame.code == 0x46, frame.payload.count > 2, frame.payload[0] == 0x01,
                      let readout = Readout.allCases.first(where: { $0.pid == frame.payload[1] }),
                      let value = readout.decode(Array(frame.payload[2...])) {
                lastValue = .now
                onValue(readout, value)
            }
        }
    }

    /// Ends the session, for a lost link or because the user stopped.
    public func close() {
        closed = true
        if let waiting { finish(waiting.id, nil) }
    }

    /// Only returns by throwing.
    public func run() async throws {
        guard try await ask(.version) != nil else { throw Failure.wrongAdapter }
        _ = try await ask(.linkAdapter)
        guard try await ask(.linkCar, timeout: .seconds(15))?.isOK == true,
              let supported = try await ask(.supportedPids, timeout: .seconds(4)), !supported.isStatus
        else { throw Failure.carNotAnswering }
        let pids = Readout.allCases.compactMap(\.pid).filter(supported.payload.contains)

        var nextTrans = ContinuousClock.now + timing.firstTrans
        while true {
            _ = try await ask(.clearPids)
            guard try await ask(.setPids(pids))?.isOK == true, try await ask(.stream(true))?.isOK == true
            else { throw Failure.carNotAnswering }
            lastValue = .now
            while ContinuousClock.now < nextTrans {
                try await Task.sleep(for: timing.poll)
                if closed { throw Failure.linkLost }
                if ContinuousClock.now - lastValue > timing.stall { throw Failure.stalled }
            }
            // The adapter can't read this one while streaming, so the other values pause for a few seconds.
            _ = try await ask(.stream(false))
            if let value = try await transTemp() { onValue(.trans, value) }
            nextTrans = ContinuousClock.now + timing.transEvery
        }
    }

    private func transTemp() async throws -> Double? {
        guard let found = try await ask(.findTransTemp, timeout: .seconds(20)), !found.isStatus,
              found.payload.count >= 2, found.payload.contains(where: { $0 != 0 }) else { return nil }
        let handle = Array(found.payload.prefix(2))
        guard let read = try await ask(.readTransTemp(handle: handle), timeout: .seconds(3)), !read.isStatus,
              read.payload.count >= 10, Array(read.payload.prefix(2)) == handle else { return nil }
        // A little-endian double, in 1/16 °C.
        let bits = read.payload[2..<10].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let value = Double(bitPattern: bits)
        return value.isFinite ? Readout.fahrenheit(value / 16) : nil
    }

    /// Sends a command and waits for its answer, whose code is always one higher. Nil if none came in time.
    private func ask(_ command: Command, timeout: Duration = .seconds(3)) async throws -> Frame? {
        try Task.checkCancellation()
        if closed { throw Failure.linkLost }
        requests += 1
        let id = requests
        let frame = await withCheckedContinuation { reply in
            waiting = (id, command.code &+ 1, reply)
            Task {
                try? await Task.sleep(for: timeout)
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
