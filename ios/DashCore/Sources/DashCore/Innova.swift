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
    /// `interval` is the pause between values in ms. The official app uses 50 and 100.
    case setPids([UInt8], interval: UInt8 = 50)
    case stream(Bool)
    /// Reads the PID list once.
    case readOnce
    /// Asks for the handle that `readService` needs.
    case findService(ServiceItem)
    case readService(handle: [UInt8])
    case moduleList
    case moduleCodes(Module)

    public enum ServiceItem: UInt8 {
        case transTemp = 0x2B, leftFront = 0x2F, leftRear = 0x30, rightFront = 0x31, rightRear = 0x32
    }

    var code: UInt8 {
        switch self {
        case .version: 0xE1
        case .linkAdapter: 0x47
        case .linkCar: 0x48
        case .supportedPids: 0x41
        case .clearPids: 0x43
        case .setPids: 0x42
        case .stream: 0x46
        case .readOnce: 0x45
        case .findService: 0x61
        case .readService: 0x62
        case .moduleList, .moduleCodes: 0x80
        }
    }

    private var payload: [UInt8] {
        switch self {
        case .version, .linkAdapter, .linkCar, .supportedPids, .clearPids, .readOnce: []
        case .setPids(let pids, let interval): [interval, 0, 1] + pids
        case .stream(let on): [on ? 1 : 0]
        case .findService(let item): [item.rawValue, 0x04]
        case .readService(let handle): Array(handle.prefix(2))
        case .moduleList: [4, 0, 0, 0, 0x65, 0, 0, 0, 4, 0, 0x03, 0]
        case .moduleCodes(let module): [4, 0, 0, 0, 0x65, 0, 0, 0, 4, 0, 0x05, module.rawValue, 0, 0xFF, 0xFF]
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
    /// The longest reply to any `Command` is a module's 261-byte code report, so a larger length means a damaged frame.
    private static let maxLength = 512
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

    /// Drops a half-received reply that never finished, so it can't swallow the next one.
    mutating func reset() { buffer = [] }
}
