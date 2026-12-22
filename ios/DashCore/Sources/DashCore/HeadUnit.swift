import Foundation

/// The car's climate system as Winter Mode on the head unit last saw it.
public struct ClimateState: Codable, Equatable, Sendable {
    public let ac: Bool
    public let recirculation: Bool
    /// 0 = off … 7
    public let fan: Int
    /// 409 means HI.
    public let setF: Double
    public let frontDefrost: Bool
    public let rearDefrost: Bool

    public var temperature: String { setF >= 100 ? "HI" : setF < 40 ? "LO" : "\(Int(setF.rounded()))°F" }
}

/// One line of JSON from the head unit. It sends the age rather than the time because its clock is off.
public struct HeadUnitMessage: Decodable, Equatable {
    public let climate: ClimateState?
    /// Seconds since the car reported it.
    public let age: Double?

    public init?(line: Data) {
        guard let message = try? JSONDecoder().decode(Self.self, from: line) else { return nil }
        self = message
    }
}

public enum HeadUnit {
    public static let port: UInt16 = 8613

    /// The head unit's address on its own Wi-Fi: the first one in the phone's network.
    public static func address(phone: UInt32, mask: UInt32) -> String? {
        let host = (phone & mask) | 1
        guard mask != 0, mask != .max, host != phone else { return nil }
        return [24, 16, 8, 0].map { String(host >> $0 & 0xFF) }.joined(separator: ".")
    }
}
