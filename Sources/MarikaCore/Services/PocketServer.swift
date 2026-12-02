import Darwin
import Foundation
import Network
import Security

/// Separate from the loopback agent bridge: opt-in TLS listener on one private LAN interface.
public final class PocketServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.marika.pocket")
    private let handler: @Sendable (PocketRequest) async -> PocketResponse
    private var connections: [UUID: NWConnection] = [:]
    public let host: String
    public init(host: String, identity: PocketIdentity, port: UInt16 = 8768, handler: @escaping @Sendable (PocketRequest) async -> PocketResponse) throws {
        guard Self.isLocalAddress(host), let secIdentity = sec_identity_create(identity.identity) else { throw URLError(.badURL) }
        self.host = host; self.handler = handler
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        let parameters = NWParameters(tls: tls, tcp: .init())
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        listener = try NWListener(using: parameters)
    }
    public func start() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let waiter = PocketStartWaiter(continuation)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let self, let port = self.listener.port { waiter.finish(.success("https://\(self.host):\(port.rawValue)/pocket")) }
                case .failed(let error): waiter.finish(.failure(error))
                case .cancelled: waiter.finish(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.connections.count < 32 else { connection.cancel(); return }
                let id = UUID(); self.connections[id] = connection
                connection.stateUpdateHandler = { [weak self, weak connection] state in
                    if case .cancelled = state { self?.connections.removeValue(forKey: id) }
                    if case .failed = state { connection?.cancel(); self?.connections.removeValue(forKey: id) }
                }
                connection.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 20) { connection.cancel() }
                self.receive(connection, data: Data())
            }
            listener.start(queue: queue)
        }
    }
    public func stop() {
        listener.cancel()
        queue.async { [self] in for connection in connections.values { connection.cancel() }; connections.removeAll() }
    }
    deinit { listener.cancel() }
    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, complete, error in
            guard let self else { connection.cancel(); return }
            var buffer = data; if let chunk { buffer.append(chunk) }
            guard buffer.count <= 1_050_000 else { connection.cancel(); return }
            if let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headers = String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let lengths = headers.dropFirst().filter { $0.lowercased().hasPrefix("content-length:") }
                guard headers.first == "POST /pocket HTTP/1.1", lengths.count == 1,
                      !headers.contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }),
                      let length = Int(lengths[0].dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)), (0...1_000_000).contains(length) else { connection.cancel(); return }
                if buffer.count >= boundary.upperBound + length {
                    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                    guard let request = try? decoder.decode(PocketRequest.self, from: buffer.subdata(in: boundary.upperBound..<(boundary.upperBound + length))) else { connection.cancel(); return }
                    Task {
                        let response = await self.handler(request)
                        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
                        guard let body = try? encoder.encode(response), body.count <= 2_000_000 else { connection.cancel(); return }
                        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
                        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                    }
                    return
                }
            } else if buffer.count > 16_384 { connection.cancel(); return }
            if complete || error != nil { connection.cancel() } else { self.receive(connection, data: buffer) }
        }
    }
    public static func isLocalAddress(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1])) || address == "127.0.0.1"
    }
    public static func localAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var values: [(String, String)] = []
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let item = current {
            defer { current = item.pointee.ifa_next }
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: hostname), name = String(cString: item.pointee.ifa_name)
            if host != "127.0.0.1", isLocalAddress(host) { values.append((name, host)) }
        }
        return values.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
private final class PocketStartWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    init(_ continuation: CheckedContinuation<String, Error>) { self.continuation = continuation }
    func finish(_ result: Result<String, Error>) {
        lock.lock(); let value = continuation; continuation = nil; lock.unlock()
        value?.resume(with: result)
    }
}
