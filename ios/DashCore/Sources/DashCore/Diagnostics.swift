import Foundation

public enum Wheel: String, CaseIterable, Codable, Identifiable, Sendable {
    case leftFront = "Left front", rightFront = "Right front", leftRear = "Left rear", rightRear = "Right rear"

    public var id: Self { self }

    /// Which rear is which isn't proven: both read the same pressure when the protocol was decoded.
    var item: Command.ServiceItem {
        switch self {
        case .leftFront: .leftFront
        case .rightFront: .rightFront
        case .leftRear: .leftRear
        case .rightRear: .rightRear
        }
    }
}

/// The modules in this car's list. Six of them aren't fitted and never answer.
public enum Module: UInt8, CaseIterable, Codable, Sendable {
    case engine = 0x01, brakes = 0x02, airbags = 0x1F, tires = 0x62, body = 0x4D, climate = 0x4B, cluster = 0x54
    case occupant = 0x3F, steering = 0x50
    case x10 = 0x10, x4C = 0x4C, x4E = 0x4E, x4F = 0x4F, x5A = 0x5A, x1C = 0x1C

    public var name: String {
        switch self {
        case .engine: "Engine"
        case .brakes: "ABS and traction"
        case .airbags: "Airbags"
        case .tires: "Tire pressure"
        case .body: "Body control"
        case .climate: "Climate"
        case .cluster: "Instrument cluster"
        case .occupant: "Occupant sensor"
        case .steering: "Power steering"
        default: "Module " + String(rawValue, radix: 16, uppercase: true)
        }
    }

    /// `… AA count (id 00 01 FF FF)×count`
    static func list(from p: [UInt8]) -> [Module]? {
        guard p.count >= 6, p[4] == 0xAA else { return nil }
        return (0..<Int(p[5])).compactMap { i in 6 + i * 5 < p.count ? Module(rawValue: p[6 + i * 5]) : nil }
    }
}

public struct TroubleCode: Codable, Hashable, Sendable {
    /// For example `P0301`.
    public let code: String
    public let failureType: UInt8
    let status: UInt8

    public var isActive: Bool { status & 0x01 != 0 }
    public var isPending: Bool { status & 0x04 != 0 }
    public var state: String { isActive ? "Active now" : isPending ? "Pending" : "Stored earlier" }

    public var meaning: String {
        if let known = knownCodes[code] { return known }
        return switch code.prefix(2) {
        case "P0", "P2": "Engine or transmission code"
        case "P1", "P3": "Ford engine or transmission code"
        default:
            switch code.first {
            case "C": "Chassis code (brakes, steering)"
            case "B": "Body code"
            default: "Communication code"
            }
        }
    }

    init(_ hi: UInt8, _ lo: UInt8, failureType: UInt8, status: UInt8) {
        let letter = ["P", "C", "B", "U"][Int(hi >> 6)]
        code = letter + String(format: "%d%X%02X", Int(hi >> 4 & 3), Int(hi & 0x0F), Int(lo))
        self.failureType = failureType
        self.status = status
    }
}

public struct ModuleReport: Codable, Hashable, Sendable {
    public let module: Module
    public let codes: [TroubleCode]

    /// `00 01 00 00 AA FF FF id … (19 bytes)`, then `hi lo failure-type status 11` per code until zeros.
    public init?(_ p: [UInt8]) {
        guard p.count >= 19, p[4] == 0xAA, let module = Module(rawValue: p[7]) else { return nil }
        self.module = module
        codes = stride(from: 19, to: p.count - 4, by: 5)
            .prefix { p[$0] != 0 || p[$0 + 1] != 0 }
            .map { TroubleCode(p[$0], p[$0 + 1], failureType: p[$0 + 2], status: p[$0 + 3]) }
    }
}

/// Check-engine light and emissions self-tests, from PID 01.
public struct EngineStatus: Codable, Equatable, Sendable {
    public struct Monitor: Codable, Hashable, Sendable { public let name: String, isComplete: Bool }
    public let lightOn: Bool
    public let codeCount: Int
    public let monitors: [Monitor]

    public init?(_ d: [UInt8]) {
        guard d.count >= 4 else { return nil }
        lightOn = d[0] & 0x80 != 0
        codeCount = Int(d[0] & 0x7F)
        let continuous = ["Misfire", "Fuel system", "Components"].enumerated()
            .filter { d[1] >> $0.offset & 1 == 1 }
            .map { Monitor(name: $0.element, isComplete: d[1] >> ($0.offset + 4) & 1 == 0) }
        let others = ["Catalyst", "Heated catalyst", "EVAP", "Secondary air", "A/C refrigerant", "O2 sensor", "O2 sensor heater", "EGR / VVT"]
            .enumerated()
            .filter { d[2] >> $0.offset & 1 == 1 }
            .map { Monitor(name: $0.element, isComplete: d[3] >> $0.offset & 1 == 0) }
        monitors = continuous + others
    }
}
