import Foundation

public struct TireReading: Codable, Equatable, Sendable {
    public let psi: Double
    public let at: Date

    public init(psi: Double, at: Date) { self.psi = psi; self.at = at }
}

public struct Warning: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
}

/// The limits that were right for this car in the old dashboard app.
public enum Warnings {
    static let coolant = 235.0, trans = 240.0, lowVolts = 12.4, highVolts = 15.2, tire = 28.0, fuel = 10.0

    /// `value` returns only readings that are recent enough to trust.
    public static func check(value: (Readout) -> Double?, tires: [Wheel: TireReading], engineLight: Bool, now: Date) -> [Warning] {
        var found: [Warning] = []
        func add(_ id: String, _ title: String, _ detail: String) { found.append(Warning(id: id, title: title, detail: detail)) }

        if let t = value(.coolant), t >= coolant { add("coolant", "Engine hot", "Coolant \(Int(t))°F") }
        if let t = value(.trans), t >= trans { add("trans", "Transmission hot", "Fluid \(Int(t))°F") }
        if let v = value(.volts) {
            if v < lowVolts, value(.rpm) ?? 0 > 500 { add("notCharging", "Not charging", String(format: "%.1f V with the engine running", v)) }
            if v > highVolts { add("highVolts", "Voltage high", String(format: "%.1f V", v)) }
        }
        let low = Wheel.allCases.filter { wheel in
            tires[wheel].map { $0.psi > 3 && $0.psi < tire && now.timeIntervalSince($0.at) < 24 * 3600 } ?? false
        }
        if !low.isEmpty { add("tire", "Tire pressure low", low.map { "\($0.rawValue) \(Int(tires[$0]!.psi)) psi" }.joined(separator: ", ")) }
        if let f = value(.fuel), f < fuel { add("fuel", "Fuel low", "\(Int(f))%" + (value(.range).map { ", about \(Int($0)) miles left" } ?? "")) }
        if engineLight { add("engine", "Check engine light is on", "Scan for codes when you're parked") }
        return found
    }
}

/// Shows a warning only after it has been true for 3 seconds, so one stray reading doesn't set it off.
public struct WarningFilter {
    private var since: [String: Date] = [:]

    public init() {}

    public mutating func update(_ found: [Warning], now: Date) -> [Warning] {
        since = Dictionary(uniqueKeysWithValues: found.map { ($0.id, since[$0.id] ?? now) })
        return found.filter { now.timeIntervalSince(since[$0.id]!) >= 3 }
    }
}
