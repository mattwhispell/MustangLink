import Foundation

/// 0-30, 0-60, rolling 5-60, 60-0 and quarter-mile times from the car's speed. Readings are ~0.4-0.8 s apart, so the
/// moment a speed was crossed is interpolated.
public struct RunTimer {
    public private(set) var zeroTo30: Double?
    public private(set) var zeroTo60: Double?
    public private(set) var fiveTo60: Double?
    public private(set) var sixtyToZero: Double?
    public private(set) var quarterMile: Double?
    public private(set) var quarterMileMph: Double?
    public var bestZeroTo60: Double?
    public var bestFiveTo60: Double?
    /// Forward acceleration in g.
    public private(set) var acceleration = 0.0

    private struct Launch {
        var start, stopped, firstAt, firstMph, miles: Double
        var isRefined = false
        var peak = 0.0
    }

    /// A gap longer than this makes the times meaningless.
    private static let maxGap = 2.0
    private var last: (at: Double, mph: Double)?
    private var recent: [(at: Double, mph: Double)] = []
    private var stoppedAt: Double?
    private var launch: Launch?
    private var brakeStart: Double?
    private var rollArmed = false
    private var roll: (start: Double, peak: Double)?

    public init() {}

    public var isRunning: Bool { launch != nil || brakeStart != nil || roll != nil }

    public var status: String {
        guard let last else { return "Waiting for speed" }
        if let launch { return String(format: "%@ · %.1f s", zeroTo60Done ? "¼ mile" : "0-60", last.at - launch.start) }
        if let roll { return String(format: "5-60 · %.1f s", last.at - roll.start) }
        if brakeStart != nil { return "60-0" }
        return stoppedAt != nil ? "Ready: go" : rollArmed ? "Ready for 5-60" : "Stop fully to get ready"
    }

    private var zeroTo60Done = false

    public mutating func clearTimes(andBests: Bool) {
        zeroTo30 = nil; zeroTo60 = nil; fiveTo60 = nil; sixtyToZero = nil; quarterMile = nil; quarterMileMph = nil
        if andBests { bestZeroTo60 = nil; bestFiveTo60 = nil }
    }

    public mutating func add(mph: Double, at now: Double) {
        defer { last = (now, mph) }
        guard let last, now > last.at, now - last.at <= Self.maxGap else {
            launch = nil; brakeStart = nil; roll = nil
            stoppedAt = mph < 0.5 ? now : nil
            rollArmed = mph < 5
            recent = [(now, mph)]
            acceleration = 0
            return
        }
        let gap = now - last.at

        /// When the speed rose through this value since the last reading.
        func crossed(_ target: Double) -> Double? {
            last.mph < target && mph >= target ? last.at + (target - last.mph) / (mph - last.mph) * gap : nil
        }

        updateAcceleration(mph, now)
        updateRoll(mph, now, crossed(5), crossed(60))

        if mph < 0.5 {
            if let brakeStart {
                let time = last.at + gap / 2 - brakeStart
                if (1...15).contains(time) { sixtyToZero = time }
            }
            brakeStart = nil
            launch = nil
            stoppedAt = now
            return
        }

        if launch == nil, let stopped = stoppedAt {
            // It pulled away somewhere between the two readings; the next one narrows that down.
            let start = (stopped + now) / 2
            launch = Launch(start: start, stopped: stopped, firstAt: now, firstMph: mph, miles: mph / 2 * (now - start) / 3600)
            zeroTo60Done = false
        } else if var l = launch {
            if !l.isRefined {
                l.isRefined = true
                // Run the first two moving readings back to zero. Under 2 mph the first is too coarse for that.
                if l.firstMph >= 1.86, mph > l.firstMph {
                    l.start = min(max(l.firstAt - l.firstMph * (now - l.firstAt) / (mph - l.firstMph), l.stopped), l.firstAt)
                    l.miles = l.firstMph / 2 * (l.firstAt - l.start) / 3600
                }
            }
            l.miles += (mph + last.mph) / 2 * gap / 3600
            launch = l
        }
        stoppedAt = nil

        if var l = launch {
            l.peak = max(l.peak, mph)
            launch = l
            if let at = crossed(30), (1...20).contains(at - l.start) { zeroTo30 = at - l.start }
            if let at = crossed(60), !zeroTo60Done {
                zeroTo60Done = true
                let time = at - l.start
                if (2...30).contains(time) {
                    zeroTo60 = time
                    bestZeroTo60 = min(bestZeroTo60 ?? time, time)
                }
            }
            if l.miles >= 0.25 {
                let time = now - l.start - (l.miles - 0.25) / mph * 3600
                if (5...40).contains(time) { quarterMile = time; quarterMileMph = mph }
                launch = nil
            } else if now - l.start > 40 || mph < l.peak - 5 {
                launch = nil   // an ordinary pull-away
            }
        }

        if last.mph >= 60, mph < 60 { brakeStart = last.at + (last.mph - 60) / (last.mph - mph) * gap }
        if let start = brakeStart, mph > 62 || now - start > 15 { brakeStart = nil }
    }

    private mutating func updateRoll(_ mph: Double, _ now: Double, _ crossed5: Double?, _ crossed60: Double?) {
        if mph < 5 { rollArmed = true; roll = nil; return }
        if rollArmed, let crossed5 { roll = (crossed5, mph) }
        rollArmed = false
        guard var r = roll else { return }
        r.peak = max(r.peak, mph)
        roll = r
        if let crossed60 {
            let time = crossed60 - r.start
            if (1.5...30).contains(time) {
                fiveTo60 = time
                bestFiveTo60 = min(bestFiveTo60 ?? time, time)
            }
            roll = nil
        } else if mph < r.peak - 5 || now - r.start > 30 {
            roll = nil
        }
    }

    /// The car reports whole km/h, sometimes in bursts, so the slope needs a third of a second or more.
    private mutating func updateAcceleration(_ mph: Double, _ now: Double) {
        recent.append((now, mph))
        recent.removeAll { now - $0.at > 1.6 }
        if let first = recent.first, now - first.at >= 0.35 {
            let g = (mph - first.mph) * 0.44704 / (now - first.at) / 9.80665
            if abs(g) < 1.3 { acceleration = acceleration * 0.4 + g * 0.6 }
        }
    }
}

/// Forward and sideways g from the phone's accelerometer, however the phone is mounted. It learns which way is forward
/// while the car speeds up and slows down.
public struct GMeter {
    public private(set) var forward = 0.0
    /// Positive to the right.
    public private(set) var sideways = 0.0
    public private(set) var peakForward = 0.0
    public private(set) var peakBraking = 0.0
    public private(set) var peakSideways = 0.0
    private var axis = SIMD3<Double>()
    private var learned = 0.0

    public init() {}

    public var isReady: Bool { learned >= 3 }

    public mutating func clearPeaks() { peakForward = 0; peakBraking = 0; peakSideways = 0 }

    /// `user` and `gravity` as Core Motion gives them, `carAcceleration` in g from the car's speed.
    public mutating func add(user: SIMD3<Double>, gravity: SIMD3<Double>, carAcceleration: Double) {
        let down = gravity / max(length(gravity), 0.001)
        let level = user - dot(user, down) * down
        if abs(carAcceleration) > 0.1 {
            axis += level * carAcceleration
            learned += abs(carAcceleration)
        }
        let size = length(axis)
        guard isReady, size > 0.001 else { return }
        let ahead = axis / size
        let right = cross(down, ahead)
        forward += (dot(level, ahead) - forward) * 0.2
        sideways += (dot(level, right) - sideways) * 0.2
        peakForward = max(peakForward, forward)
        peakBraking = max(peakBraking, -forward)
        peakSideways = max(peakSideways, abs(sideways))
    }

    private func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }
    private func length(_ a: SIMD3<Double>) -> Double { dot(a, a).squareRoot() }
    private func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}

/// The car doesn't report its gear, but each one has its own ratio of engine to road speed.
public struct GearEstimator {
    /// Ford 6R80 automatic.
    private static let ratios = [4.171, 2.340, 1.521, 1.143, 0.867, 0.691]
    /// rpm per mph per unit of gear ratio (axle and tires). Measured on this car, and it keeps learning.
    private var k = 21.0 * 1.609344
    private var shown: Int?
    private var candidate: Int?
    private var misses = 0

    public init() {}

    /// Call for every new rpm or speed. Holds the last gear through a shift.
    public mutating func update(rpm: Double, mph: Double) -> Int? {
        guard let gear = match(rpm: rpm, mph: mph) else {
            misses += 1
            // Far more revs than the shown gear allows: slowing down or a kickdown, so it's gone.
            let dropped = shown.map { mph < 5 || rpm / mph > 1.25 * k * Self.ratios[$0 - 1] } ?? false
            if dropped || misses >= 6 { shown = nil; candidate = nil }
            return shown
        }
        misses = 0
        // Twice in a row before it changes, so one mismatched pair doesn't flicker.
        if gear == shown { candidate = nil } else if gear == candidate { shown = gear; candidate = nil } else { candidate = gear }
        return shown
    }

    mutating func match(rpm: Double, mph: Double) -> Int? {
        guard mph >= 5, rpm >= 500 else { return nil }
        let ratio = rpm / mph / k
        // At low speed the torque converter slips, so first gear reads high.
        if ratio >= 0.92 * Self.ratios[0], mph < 25 { return 1 }
        let errors = Self.ratios.map { abs(log(ratio / $0)) }
        let best = errors.indices.min { errors[$0] < errors[$1] }!
        guard errors[best] <= 0.09 else { return nil }
        if errors[best] < 0.04, best >= 2, mph > 19 {
            k = min(max(k * (0.995 + 0.005 * ratio / Self.ratios[best]), 29), 40)
        }
        return best + 1
    }
}
