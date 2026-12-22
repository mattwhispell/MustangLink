import Foundation

public struct TripTotals: Codable, Equatable, Sendable {
    public var start: Date?
    public var end: Date?
    public var miles = 0.0
    public var gallons = 0.0
    public var movingSeconds = 0.0
    public var maxMph = 0.0
    public var maxRpm = 0.0

    public init() {}

    mutating func add(at now: Date, seconds: Double, mph: Double, gph: Double, rpm: Double) {
        if start == nil { start = now }
        end = now
        miles += mph * seconds / 3600
        gallons += gph * seconds / 3600
        if mph > 1 { movingSeconds += seconds }
        maxMph = max(maxMph, mph)
        maxRpm = max(maxRpm, rpm)
    }

    /// Nil while too little was driven to say.
    public var mpg: Double? { gallons < 0.005 || miles < 0.12 ? nil : miles / gallons }
    public var averageMph: Double? { movingSeconds > 10 ? miles / (movingSeconds / 3600) : nil }

    /// Name and value pairs for the screens.
    public var rows: [[String]] {
        func number(_ value: Double?, _ digits: Int, _ unit: String) -> String {
            value.map { ($0.formatted(.number.precision(.fractionLength(digits)).grouping(.never)) + " " + unit).trimmingCharacters(in: .whitespaces) } ?? "–"
        }
        return [
            ["Distance", number(miles, 1, "mi")],
            ["Economy", number(mpg, 1, "mpg")],
            ["Fuel used", number(gallons, 2, "gal")],
            ["Moving", Duration.seconds(movingSeconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))],
            ["Average, top speed", number(averageMph, 0, "") + " / " + number(maxMph, 0, "mph")],
            ["Highest rpm", number(maxRpm, 0, "")],
        ]
    }
}

/// This drive, since the last fill-up, trip A, and the last 20 drives. The fuel used comes from the airflow and is
/// corrected with the amounts pumped at fill-ups.
public struct TripBook: Codable, Equatable, Sendable {
    public private(set) var drive = TripTotals()
    public private(set) var tank = TripTotals()
    public private(set) var tripA = TripTotals()
    public private(set) var history: [TripTotals] = []
    /// Multiplies the fuel estimate.
    public private(set) var calibration = 1.0
    public private(set) var calibrationCount = 0
    /// The finished tank, waiting to be compared with the pumped amount.
    private(set) var lastTank: TripTotals?
    private var lastFuel: Double?

    private static let tankGallons = 16.0
    private static let newDriveGap: TimeInterval = 10 * 60
    private static let fillJump = 15.0

    public init() {}

    /// Gallons per hour for an airflow in g/s.
    public func fuelRate(maf: Double) -> Double { maf / 14.7 / 745 * 3600 / 3.785411784 * calibration }

    public mutating func add(at now: Date, seconds: Double, mph: Double, maf: Double, rpm: Double, fuel: Double?) {
        if let end = drive.end, now.timeIntervalSince(end) > Self.newDriveGap {
            if drive.miles >= 0.06 { history = Array(([drive] + history).prefix(20)) }
            drive = TripTotals()
        }
        if let fuel {
            // Only while stopped: the level sloshes around when driving.
            if mph < 1, let lastFuel, fuel - lastFuel >= Self.fillJump { startTank() }
            lastFuel = fuel
        }
        let gph = fuelRate(maf: maf)
        drive.add(at: now, seconds: seconds, mph: mph, gph: gph, rpm: rpm)
        tank.add(at: now, seconds: seconds, mph: mph, gph: gph, rpm: rpm)
        tripA.add(at: now, seconds: seconds, mph: mph, gph: gph, rpm: rpm)
    }

    public mutating func resetTripA() { tripA = TripTotals() }

    private mutating func startTank() {
        if tank.miles >= 0.6 { lastTank = tank }
        tank = TripTotals()
    }

    /// The pump put this many gallons in. Returns what was done with it, for the screen.
    public mutating func filledUp(gallons: Double) -> String {
        // Shortly after a detected fill-up the amount belongs to the tank before it.
        if lastTank == nil || tank.miles >= 12.5 { startTank() }
        guard let finished = lastTank else { return "Started a new tank. There was no earlier one to compare with." }
        lastTank = nil
        guard finished.gallons >= 2.1, gallons >= 2.1, finished.miles >= 25 else {
            return "Started a new tank. The last one was too short to compare (25 miles and 2 gallons needed)."
        }
        let error = gallons / finished.gallons
        guard (0.6...1.4).contains(error), (0.5...2).contains(calibration * error) else {
            return String(format: "Started a new tank. %.1f gal is too far from the estimated %.1f gal, so it wasn't used.", gallons, finished.gallons)
        }
        // Averaged with up to 4 earlier tanks.
        let weight = Double(min(calibrationCount, 4))
        calibration = (calibration * weight + calibration * error) / (weight + 1)
        calibrationCount += 1
        return String(format: "Compared %.1f gal pumped with %.1f gal estimated. Fuel numbers are now corrected by ×%.2f.", gallons, finished.gallons, calibration)
    }

    /// Miles left at this car's own economy, from this tank or else the recent drives.
    public func range(fuel: Double?) -> Double? {
        guard let fuel, (0...100).contains(fuel) else { return nil }
        var miles = tank.miles, gallons = tank.gallons
        if miles < 25 || gallons < 0.26 {
            miles = (history + [drive]).reduce(0) { $0 + $1.miles }
            gallons = (history + [drive]).reduce(0) { $0 + $1.gallons }
            guard miles >= 37, gallons >= 0.26 else { return nil }
        }
        let mpg = miles / gallons
        return (4.7...117).contains(mpg) ? fuel / 100 * Self.tankGallons * mpg : nil
    }
}
