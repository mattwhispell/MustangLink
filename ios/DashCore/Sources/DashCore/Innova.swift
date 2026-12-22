/// The HT500's own protocol (docs/ht500-protocol.md). It claims to be an ELM327 but ignores every OBD request.
///
/// Safety: these cases are the only things the app can send. All of them are plain reads. The adapter has other
/// commands that may erase trouble codes or reset service lights, so don't add one without proof that it only reads.
public enum Command: Equatable {
    case version
    case linkAdapter
    /// Takes ~5 s: the adapter finds the car's network.
    case linkCar
    case supportedPids
    case clearPids
    case setPids([UInt8])
    case stream(Bool)
    /// Asks for the handle that `readTransTemp` needs.
    case findTransTemp
    case readTransTemp(handle: [UInt8])

    var code: UInt8 {
        switch self {
        case .version: 0xE1
        case .linkAdapter: 0x47
        case .linkCar: 0x48
        case .supportedPids: 0x41
        case .clearPids: 0x43
        case .setPids: 0x42
        case .stream: 0x46
        case .findTransTemp: 0x61
        case .readTransTemp: 0x62
        }
    }

    private var payload: [UInt8] {
        switch self {
        case .version, .linkAdapter, .linkCar, .supportedPids, .clearPids: []
        case .setPids(let pids): [50, 0, 1] + pids   // 50 ms between values, the fastest the adapter manages
        case .stream(let on): [on ? 1 : 0]
        case .findTransTemp: [0x2B, 0x04]
        case .readTransTemp(let handle): Array(handle.prefix(2))
        }
    }

    /// `AD code length payload checksum`
    public var bytes: [UInt8] {
        let body = [0xAD, code, UInt8(payload.count)] + payload
        return body + [checksum(body)]
    }
}

func checksum(_ bytes: some Sequence<UInt8>) -> UInt8 { bytes.reduce(0, &+) }

/// A message from the adapter: `DA code length:u16 payload checksum` (data) or `DD …` (status).
public struct Frame: Equatable {
    public let isStatus: Bool
    public let code: UInt8
    public let payload: [UInt8]

    var isOK: Bool { isStatus && payload.starts(with: [0xC1, 0x00]) }
}

/// Turns the Bluetooth byte stream into frames, skipping anything damaged.
public struct FrameParser {
    /// The longest reply to any `Command` is the 40-byte PID list, so a larger length means a damaged frame.
    private static let maxLength = 128
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) -> [Frame] {
        buffer += bytes
        var frames: [Frame] = []
        while true {
            buffer = Array(buffer.drop { $0 != 0xDA && $0 != 0xDD })
            guard buffer.count >= 4 else { return frames }
            let length = Int(buffer[2]) | Int(buffer[3]) << 8
            guard length <= Self.maxLength else { buffer.removeFirst(); continue }
            guard buffer.count >= length + 5 else { return frames }
            guard checksum(buffer[..<(length + 4)]) == buffer[length + 4] else { buffer.removeFirst(); continue }
            frames.append(Frame(isStatus: buffer[0] == 0xDD, code: buffer[1], payload: Array(buffer[4..<(length + 4)])))
            buffer.removeFirst(length + 5)
        }
    }
}
