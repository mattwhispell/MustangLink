import Foundation

/// Everything the app can show, in US units.
public enum Readout: String, CaseIterable, Codable, Identifiable {
    case rpm, speed, coolant, trans, volts, fuel, load, throttle, intake, outside

    public var id: Self { self }

    /// Standard OBD mode 01 PID. The transmission temperature has none and is read separately.
    public var pid: UInt8? {
        switch self {
        case .rpm: 0x0C
        case .speed: 0x0D
        case .coolant: 0x05
        case .trans: nil
        case .volts: 0x42
        case .fuel: 0x2F
        case .load: 0x04
        case .throttle: 0x11
        case .intake: 0x0F
        case .outside: 0x46
        }
    }

    public var name: String {
        switch self {
        case .rpm: "RPM"
        case .speed: "Speed"
        case .coolant: "Coolant"
        case .trans: "Trans"
        case .volts: "Battery"
        case .fuel: "Fuel"
        case .load: "Load"
        case .throttle: "Throttle"
        case .intake: "Intake air"
        case .outside: "Outside"
        }
    }

    public var unit: String {
        switch self {
        case .rpm: "rpm"
        case .speed: "mph"
        case .coolant, .trans, .intake, .outside: "°F"
        case .volts: "V"
        case .fuel, .load, .throttle: "%"
        }
    }

    /// Older values are hidden rather than shown as if they were current.
    public var maxAge: TimeInterval {
        switch self {
        case .rpm, .speed, .load, .throttle: 5
        case .trans: 15 * 60
        default: 60
        }
    }

    public func text(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(self == .volts ? 1 : 0)).grouping(.never))
    }

    /// The value from the PID's data bytes (SAE J1979 formulas).
    public func decode(_ d: [UInt8]) -> Double? {
        let twoBytes = self == .rpm || self == .volts
        guard d.count >= (twoBytes ? 2 : 1) else { return nil }
        let a = Double(d[0])
        let ab = twoBytes ? a * 256 + Double(d[1]) : a
        switch self {
        case .rpm: return ab / 4
        case .volts: return ab / 1000
        case .speed: return a * 0.621371
        case .coolant, .intake, .outside: return Self.fahrenheit(a - 40)
        case .fuel, .load, .throttle: return a * 100 / 255
        case .trans: return nil
        }
    }

    static func fahrenheit(_ celsius: Double) -> Double { celsius * 9 / 5 + 32 }
}
