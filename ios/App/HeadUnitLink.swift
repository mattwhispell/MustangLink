import DashCore
import Foundation
import Network

/// Listens to Winter Mode on the head unit, over the Wi-Fi that wireless CarPlay uses. Everything runs on the main queue.
final class HeadUnitLink {
    var onMessage: (HeadUnitMessage) -> Void = { _ in }

    private var connection: NWConnection?
    private var buffer = Data()
    private var heardAt = Date.distantPast
    private var timer: Timer?

    /// The head unit sends a line every 5 seconds.
    var isConnected: Bool { Date.now.timeIntervalSince(heardAt) < 12 }

    func open() {
        guard timer == nil else { return }
        connect()
        timer = .scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self, !self.isConnected else { return }
            self.connect()
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        connection?.cancel()
        connection = nil
        heardAt = .distantPast
    }

    private func connect() {
        connection?.cancel()
        connection = nil
        buffer = Data()
        guard let address = Self.headUnitAddress() else { return }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let new = NWConnection(host: .init(address), port: .init(rawValue: HeadUnit.port)!, using: parameters)
        connection = new
        receive(on: new)
        new.start(queue: .main)
    }

    private func receive(on source: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isDone, error in
            guard let self, source === self.connection else { return }
            buffer += data ?? Data()
            while let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                if let message = HeadUnitMessage(line: buffer[..<end]) {
                    heardAt = .now
                    onMessage(message)
                }
                buffer = Data(buffer[(end + 1)...])
            }
            // Something else is answering on that address.
            if buffer.count > 4096 { return source.cancel() }
            if !isDone, error == nil { receive(on: source) }
        }
    }

    private static func headUnitAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        func ipv4(_ address: UnsafeMutablePointer<sockaddr>?) -> UInt32? {
            guard let address, address.pointee.sa_family == UInt8(AF_INET) else { return nil }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        }
        var next = first
        while let item = next?.pointee {
            if String(cString: item.ifa_name) == "en0",   // Wi-Fi
               let phone = ipv4(item.ifa_addr), let mask = ipv4(item.ifa_netmask) {
                return HeadUnit.address(phone: phone, mask: mask)
            }
            next = item.ifa_next
        }
        return nil
    }
}
