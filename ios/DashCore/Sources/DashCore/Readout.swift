import Foundation

/// Every live number the app can show, in US units.
public enum Readout: String, CaseIterable, Codable, Identifiable, Sendable {
    // Straight from the car
    case rpm, speed, coolant, volts, fuel, load, throttle, intake, outside, maf, timing
    case shortTrim1, longTrim1, shortTrim2, longTrim2, lambda1, lambda2, lambdaTarget, o2Rear1, o2Rear2
    case catalyst1, catalyst2, fuelSystem, purge, evapPressure
    case absoluteLoad, relativeThrottle, throttleB, throttleTarget, pedalD, pedalE, barometer
    case runTime, warmUps, milesWithLight, milesSinceClear
    // Read separately, or worked out by the app
    case trans, gear, mpgNow, mpgDrive, range, power, torque, gpsSpeed, altitude, heading

    public enum Group: String, CaseIterable, Sendable {
        case driving = "Driving", temperatures = "Temperatures", fuel = "Fuel and mixture", air = "Air and throttle"
        case electrical = "Electrical", counters = "Counters", gps = "GPS"
    }

    public var id: Self { self }
    public var pid: UInt8? { spec.pid }
    public var name: String { spec.name }
    public var unit: String { spec.unit }
    public var group: Group { spec.group }

    /// Seconds between readings while it's on screen; 0 = as often as possible.
    var refresh: TimeInterval {
        switch self {
        case .volts, .fuelSystem, .purge, .evapPressure, .catalyst1, .catalyst2: 5
        case .coolant, .intake, .longTrim1, .longTrim2, .trans: 10
        case .fuel, .outside, .runTime: 30
        case .barometer, .warmUps, .milesWithLight, .milesSinceClear: 60
        default: 0
        }
    }

    /// What the car has to be asked for, and how often, to show these.
    public static func demand(for shown: Set<Readout>, recording: Bool = false) -> [Readout: TimeInterval] {
        var demand: [Readout: TimeInterval] = [:]
        func add(_ readouts: [Readout], every: TimeInterval? = nil) {
            for r in readouts { demand[r] = min(demand[r] ?? .infinity, every ?? r.refresh) }
        }
        for readout in shown {
            switch readout {
            case .gear: add([.rpm, .speed])
            case .power: add([.maf])
            case .torque: add([.maf, .rpm])
            case .mpgNow: add([.maf, .speed])
            case .mpgDrive: add(tripSources, every: 4)
            case .range: add([.fuel])
            case .gpsSpeed, .altitude, .heading: break
            default: add([readout])
            }
        }
        if recording {
            add(tripSources, every: 4)
            add([.coolant, .volts, .fuel], every: 30)
        }
        return demand
    }

    /// Distance and fuel used are added up from these.
    private static let tripSources: [Readout] = [.rpm, .speed, .maf]

    /// Older values are hidden rather than shown as if they were current.
    public var maxAge: TimeInterval {
        switch self {
        case .rpm, .speed, .gear, .mpgNow, .power, .torque, .gpsSpeed, .altitude, .heading: 5
        case .trans: 16 * 60   // read every 5 minutes, up to 15 on a long highway stretch
        default: 6 * 60
        }
    }

    /// Shown as a word rather than a number.
    public var isText: Bool { self == .heading || self == .fuelSystem }
    public var decimals: Int { spec.decimals }

    public func text(_ value: Double) -> String {
        switch self {
        case .heading: return ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][Int((value / 45).rounded()) % 8]
        case .fuelSystem:
            return [1: "Open, cold", 2: "Closed", 4: "Open, load", 8: "Open, fault", 16: "Closed, fault"][Int(value)] ?? "Off"
        default: return value.formatted(.number.precision(.fractionLength(spec.decimals)).grouping(.never))
        }
    }

    /// The value from the PID's data bytes (SAE J1979 formulas).
    public func decode(_ d: [UInt8]) -> Double? {
        guard spec.pid != nil, d.count >= spec.bytes else { return nil }
        return spec.formula(d.prefix(spec.bytes).reduce(0) { $0 * 256 + Double($1) })
    }

    static func fahrenheit(_ celsius: Double) -> Double { celsius * 9 / 5 + 32 }

    static let byPid: [UInt8: Readout] = Dictionary(uniqueKeysWithValues: allCases.compactMap { r in r.pid.map { ($0, r) } })
    private static let specs: [Readout: Spec] = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.makeSpec()) })
    private var spec: Spec { Self.specs[self]! }

    private struct Spec: Sendable {
        var pid: UInt8?
        var name: String
        var unit: String
        var group: Group
        var decimals = 0
        var bytes = 1
        /// Gets the first `bytes` data bytes as one number.
        var formula: @Sendable (Double) -> Double = { $0 }
    }

    private func makeSpec() -> Spec {
        let temp: @Sendable (Double) -> Double = { Self.fahrenheit($0 - 40) }
        let catalyst: @Sendable (Double) -> Double = { Self.fahrenheit($0 / 10 - 40) }
        let percent: @Sendable (Double) -> Double = { $0 * 100 / 255 }
        let trim: @Sendable (Double) -> Double = { ($0 - 128) * 100 / 128 }
        let lambda: @Sendable (Double) -> Double = { $0 * 2 / 65536 }
        let miles: @Sendable (Double) -> Double = { $0 * 0.621371 }
        return switch self {
        case .rpm: Spec(pid: 0x0C, name: "RPM", unit: "rpm", group: .driving, bytes: 2) { $0 / 4 }
        case .speed: Spec(pid: 0x0D, name: "Speed", unit: "mph", group: .driving, formula: miles)
        case .gear: Spec(name: "Gear", unit: "", group: .driving)
        case .mpgNow: Spec(name: "MPG now", unit: "mpg", group: .driving, decimals: 1)
        case .mpgDrive: Spec(name: "MPG drive", unit: "mpg", group: .driving, decimals: 1)
        case .range: Spec(name: "Range", unit: "mi", group: .driving)
        case .power: Spec(name: "Power", unit: "hp", group: .driving)
        case .torque: Spec(name: "Torque", unit: "lb-ft", group: .driving)

        case .coolant: Spec(pid: 0x05, name: "Coolant", unit: "°F", group: .temperatures, formula: temp)
        case .trans: Spec(name: "Trans", unit: "°F", group: .temperatures)
        case .intake: Spec(pid: 0x0F, name: "Intake air", unit: "°F", group: .temperatures, formula: temp)
        case .outside: Spec(pid: 0x46, name: "Outside", unit: "°F", group: .temperatures, formula: temp)
        case .catalyst1: Spec(pid: 0x3C, name: "Catalyst 1", unit: "°F", group: .temperatures, bytes: 2, formula: catalyst)
        case .catalyst2: Spec(pid: 0x3D, name: "Catalyst 2", unit: "°F", group: .temperatures, bytes: 2, formula: catalyst)

        case .fuel: Spec(pid: 0x2F, name: "Fuel", unit: "%", group: .fuel, formula: percent)
        case .fuelSystem: Spec(pid: 0x03, name: "Fuel loop", unit: "", group: .fuel)
        case .shortTrim1: Spec(pid: 0x06, name: "Short trim 1", unit: "%", group: .fuel, decimals: 1, formula: trim)
        case .longTrim1: Spec(pid: 0x07, name: "Long trim 1", unit: "%", group: .fuel, decimals: 1, formula: trim)
        case .shortTrim2: Spec(pid: 0x08, name: "Short trim 2", unit: "%", group: .fuel, decimals: 1, formula: trim)
        case .longTrim2: Spec(pid: 0x09, name: "Long trim 2", unit: "%", group: .fuel, decimals: 1, formula: trim)
        case .lambda1: Spec(pid: 0x34, name: "Mixture 1", unit: "λ", group: .fuel, decimals: 3, bytes: 2, formula: lambda)
        case .lambda2: Spec(pid: 0x38, name: "Mixture 2", unit: "λ", group: .fuel, decimals: 3, bytes: 2, formula: lambda)
        case .lambdaTarget: Spec(pid: 0x44, name: "Mixture target", unit: "λ", group: .fuel, decimals: 3, bytes: 2, formula: lambda)
        case .o2Rear1: Spec(pid: 0x15, name: "Rear O2 1", unit: "V", group: .fuel, decimals: 2) { $0 / 200 }
        case .o2Rear2: Spec(pid: 0x19, name: "Rear O2 2", unit: "V", group: .fuel, decimals: 2) { $0 / 200 }
        case .purge: Spec(pid: 0x2E, name: "EVAP purge", unit: "%", group: .fuel, formula: percent)
        case .evapPressure: Spec(pid: 0x32, name: "EVAP pressure", unit: "Pa", group: .fuel, bytes: 2) { ($0 > 32767 ? $0 - 65536 : $0) / 4 }

        case .load: Spec(pid: 0x04, name: "Load", unit: "%", group: .air, formula: percent)
        case .absoluteLoad: Spec(pid: 0x43, name: "Absolute load", unit: "%", group: .air, bytes: 2, formula: percent)
        case .maf: Spec(pid: 0x10, name: "Airflow", unit: "g/s", group: .air, decimals: 1, bytes: 2) { $0 / 100 }
        case .throttle: Spec(pid: 0x11, name: "Throttle", unit: "%", group: .air, formula: percent)
        case .relativeThrottle: Spec(pid: 0x45, name: "Throttle, relative", unit: "%", group: .air, formula: percent)
        case .throttleB: Spec(pid: 0x47, name: "Throttle B", unit: "%", group: .air, formula: percent)
        case .throttleTarget: Spec(pid: 0x4C, name: "Throttle target", unit: "%", group: .air, formula: percent)
        case .pedalD: Spec(pid: 0x49, name: "Gas pedal D", unit: "%", group: .air, formula: percent)
        case .pedalE: Spec(pid: 0x4A, name: "Gas pedal E", unit: "%", group: .air, formula: percent)
        case .timing: Spec(pid: 0x0E, name: "Spark advance", unit: "°", group: .air, decimals: 1) { $0 / 2 - 64 }
        case .barometer: Spec(pid: 0x33, name: "Barometer", unit: "inHg", group: .air, decimals: 1) { $0 * 0.2953 }

        case .volts: Spec(pid: 0x42, name: "Battery", unit: "V", group: .electrical, decimals: 1, bytes: 2) { $0 / 1000 }

        case .runTime: Spec(pid: 0x1F, name: "Engine running", unit: "min", group: .counters, bytes: 2) { $0 / 60 }
        case .warmUps: Spec(pid: 0x30, name: "Warm-ups since clear", unit: "", group: .counters)
        case .milesWithLight: Spec(pid: 0x21, name: "With engine light", unit: "mi", group: .counters, bytes: 2, formula: miles)
        case .milesSinceClear: Spec(pid: 0x31, name: "Since codes cleared", unit: "mi", group: .counters, bytes: 2, formula: miles)

        case .gpsSpeed: Spec(name: "GPS speed", unit: "mph", group: .gps)
        case .altitude: Spec(name: "Altitude", unit: "ft", group: .gps)
        case .heading: Spec(name: "Heading", unit: "", group: .gps)
        }
    }
}
