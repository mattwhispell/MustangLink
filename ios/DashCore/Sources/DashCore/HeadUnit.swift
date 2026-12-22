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
    /// The dashboard page in front on the head unit, and the ids of the readouts on it.
    public struct Watching: Decodable, Equatable {
        public let page: String
        public let ids: [String]
        public var readouts: Set<Readout> { Set(ids.compactMap(Readout.init)) }
    }
    /// The only things the head unit can ask for. Both only read.
    public enum Action: String, Decodable { case scan, tires }

    public let climate: ClimateState?
    /// Seconds since the car reported it.
    public let age: Double?
    /// Nil while the dashboard isn't in front.
    public let watching: Watching?
    public let action: Action?

    public init?(line: Data) {
        guard let message = try? JSONDecoder().decode(Self.self, from: line) else { return nil }
        self = message
    }
}

/// A titled list on a dashboard page, already as text.
public struct PanelSection: Codable, Equatable, Sendable {
    public var title: String
    public var rows: [[String]]
    public var note: String?
    /// The raw value of a `HeadUnitMessage.Action`, and the button's text.
    public var action: String?
    public var button: String?

    public init(_ title: String, _ rows: [[String]], note: String? = nil, action: HeadUnitMessage.Action? = nil, button: String? = nil) {
        self.title = title
        self.rows = rows
        self.note = note
        self.action = action?.rawValue
        self.button = button
    }
}

/// What the phone sends to the dashboard, one line of JSON each.
public enum HeadUnitLine {
    private struct Entry: Encodable { let id, name, unit, group: String, decimals: Int, maxAge: Double }
    private struct Catalog: Encodable { let catalog: [Entry] }
    private struct Page: Encodable { let page: String, sections: [PanelSection] }
    private struct Status: Encodable { let status: String, live: Bool, warnings: [String] }

    /// Every readout the dashboard can show, so that it needs no list of its own.
    public static func catalog() -> Data {
        encode(Catalog(catalog: Readout.allCases.map {
            Entry(id: $0.rawValue, name: $0.name, unit: $0.unit, group: $0.group.rawValue, decimals: $0.decimals, maxAge: $0.maxAge)
        }))
    }

    public static func values(_ values: [Readout: Double]) -> Data {
        let parts = values.filter(\.value.isFinite).sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\"\($0.key.rawValue)\":" + ($0.key.isText ? "\"\($0.key.text($0.value))\"" : "\($0.value)") }
        return Data("{\"values\":{\(parts.joined(separator: ","))}}\n".utf8)
    }

    public static func page(_ name: String, _ sections: [PanelSection]) -> Data { encode(Page(page: name, sections: sections)) }

    public static func status(_ text: String, live: Bool, warnings: [String]) -> Data {
        encode(Status(status: text, live: live, warnings: warnings))
    }

    private static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return ((try? encoder.encode(value)) ?? Data("{}".utf8)) + Data("\n".utf8)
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
