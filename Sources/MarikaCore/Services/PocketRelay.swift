import CryptoKit
import Foundation

public struct PocketRelayFrame: Codable, Sendable {
    public let id: UUID
    public let kind: String
    public let data: Data
    public let timestamp: Int64
    public init(id: UUID, kind: String, data: Data, timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) { self.id = id; self.kind = kind; self.data = data; self.timestamp = timestamp }
}

public enum PocketRelayCrypto {
    public static func seal<T: Encodable>(_ value: T, id: UUID, kind: String, configuration: PocketRelayConfiguration, timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> PocketRelayFrame {
        guard ["request", "response"].contains(kind), configuration.encryptionKey.count == 32 else { throw PocketRelayError("Invalid relay encryption configuration.") }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let plain = try encoder.encode(value)
        guard plain.count <= 1_500_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: configuration.encryptionKey), authenticating: context(id: id, kind: kind, room: configuration.roomID, timestamp: timestamp))
        guard let data = box.combined else { throw PocketRelayError("Invalid relay encryption configuration.") }
        return PocketRelayFrame(id: id, kind: kind, data: data, timestamp: timestamp)
    }
    public static func open<T: Decodable>(_ type: T.Type, frame: PocketRelayFrame, configuration: PocketRelayConfiguration) throws -> T {
        guard frame.data.count <= 1_500_100, ["request", "response"].contains(frame.kind), configuration.encryptionKey.count == 32 else { throw URLError(.cannotDecodeContentData) }
        let age = Date().timeIntervalSince1970 - Double(frame.timestamp) / 1000
        guard age >= -60, age <= 300 else { throw PocketRelayError("Relay message expired. Refresh and try again.") }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: frame.data), using: SymmetricKey(data: configuration.encryptionKey), authenticating: context(id: frame.id, kind: frame.kind, room: configuration.roomID, timestamp: frame.timestamp))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: plain)
    }
    private static func context(id: UUID, kind: String, room: String, timestamp: Int64) -> Data { Data("marika-pocket-v1|\(room)|\(id.uuidString)|\(kind)|\(timestamp)".utf8) }
    public static func request(configuration: PocketRelayConfiguration, role: String) throws -> URLRequest {
        var request = URLRequest(url: try configuration.socketURL(role: role))
        request.setValue("Bearer " + configuration.accessKey, forHTTPHeaderField: "Authorization")
        return request
    }
    public static func decode(_ message: URLSessionWebSocketTask.Message) throws -> PocketRelayFrame {
        let data: Data
        switch message { case .data(let value): data = value; case .string(let value): data = Data(value.utf8); @unknown default: throw URLError(.cannotDecodeContentData) }
        guard data.count <= 2_100_000 else { throw URLError(.dataLengthExceedsMaximum) }
        return try JSONDecoder().decode(PocketRelayFrame.self, from: data)
    }
}

/// Phone-side RPC. The relay only sees random identifiers and authenticated ciphertext.
public actor PocketRelayClient {
    private let configuration: PocketRelayConfiguration
    private let session = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private var receiver: Task<Void, Never>?
    private var pending: [UUID: CheckedContinuation<PocketResponse, Error>] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]
    private var stopped = false

    public init(configuration: PocketRelayConfiguration, allowTestLoopback: Bool = false) throws {
        try configuration.validate(allowTestLoopback: allowTestLoopback); self.configuration = configuration
    }
    public func call(_ request: PocketRequest) async throws -> PocketResponse {
        guard !stopped else { throw CancellationError() }
        let id = UUID()
        let frame = try PocketRelayCrypto.seal(request, id: id, kind: "request", configuration: configuration)
        let data = try JSONEncoder().encode(frame)
        let socket = try connect()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                timers[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(20)); await self?.finish(id, result: .failure(URLError(.timedOut))) } catch {}
                }
                Task { [weak self] in
                    do { try await socket.send(.data(data)) }
                    catch { await self?.finish(id, result: .failure(error)) }
                }
            }
        } onCancel: { Task { await self.finish(id, result: .failure(CancellationError())) } }
    }
    public func close() {
        stopped = true; socket?.cancel(with: .goingAway, reason: nil); socket = nil; receiver?.cancel(); receiver = nil
        for id in Array(pending.keys) { finish(id, result: .failure(CancellationError())) }
        session.invalidateAndCancel()
    }
    private func connect() throws -> URLSessionWebSocketTask {
        if let socket { return socket }
        let new = session.webSocketTask(with: try PocketRelayCrypto.request(configuration: configuration, role: "phone"))
        new.maximumMessageSize = 2_100_000
        socket = new; new.resume()
        receiver = Task { [weak self] in await self?.receive(from: new) }
        return new
    }
    private func receive(from current: URLSessionWebSocketTask) async {
        do {
            while !Task.isCancelled {
                let message = try await current.receive()
                let controlData: Data
                switch message { case .data(let data): controlData = data; case .string(let text): controlData = Data(text.utf8); @unknown default: controlData = Data() }
                if let control = try? JSONDecoder().decode(RelayControl.self, from: controlData), control.type == "status", control.status == "desktop-offline" {
                    for id in Array(pending.keys) {
                        finish(id, result: .failure(PocketRelayError("Your Mac is offline. Open Marika on the Mac and try again.", macOffline: true)))
                    }
                    continue
                }
                guard let frame = try? PocketRelayCrypto.decode(message), frame.kind == "response", pending[frame.id] != nil else { continue }
                // Invalid ciphertext never satisfies a request.
                guard let response = try? PocketRelayCrypto.open(PocketResponse.self, frame: frame, configuration: configuration) else { continue }
                if let error = response.error { finish(frame.id, result: .failure(PocketRelayError(error))) }
                else { finish(frame.id, result: .success(response)) }
            }
        } catch {
            if socket === current {
                socket = nil
                for id in Array(pending.keys) { finish(id, result: .failure(error)) }
            }
        }
    }
    private struct RelayControl: Decodable { var type: String; var status: String }
    private func finish(_ id: UUID, result: Result<PocketResponse, Error>) {
        timers.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(with: result)
    }
}

public struct PocketRelayError: LocalizedError, Sendable {
    public var message: String
    public let macOffline: Bool
    public init(_ message: String, macOffline: Bool = false) { self.message = message; self.macOffline = macOffline }
    public var errorDescription: String? { message }
}

/// Mac-side outbound connection, automatically reconnecting without opening an inbound port.
public actor PocketRelayHost {
    private let configuration: PocketRelayConfiguration
    private let handler: @Sendable (PocketRequest) async -> PocketResponse
    private let status: @Sendable (Bool) -> Void
    private let session = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private var runner: Task<Void, Never>?
    private var replies: [UUID: Data] = [:]
    private var watchers: [UUID: Task<Void, Never>] = [:]
    private let replayStore: PocketRelayReplayStore

    public init(configuration: PocketRelayConfiguration, allowTestLoopback: Bool = false, replayStore: PocketRelayReplayStore? = nil, status: @escaping @Sendable (Bool) -> Void = { _ in }, handler: @escaping @Sendable (PocketRequest) async -> PocketResponse) throws {
        try configuration.validate(allowTestLoopback: allowTestLoopback); self.configuration = configuration; self.handler = handler; self.status = status
        self.replayStore = try replayStore ?? PocketRelayReplayStore()
    }
    public func start() {
        guard runner == nil else { return }
        runner = Task { [weak self] in await self?.run() }
    }
    public func stop() {
        cancelWatchers()
        runner?.cancel(); runner = nil; socket?.cancel(with: .goingAway, reason: nil); socket = nil
        session.invalidateAndCancel(); status(false)
    }
    private func run() async {
        var delay = 1
        while !Task.isCancelled {
            do {
                let current = session.webSocketTask(with: try PocketRelayCrypto.request(configuration: configuration, role: "desktop"))
                current.maximumMessageSize = 2_100_000; socket = current; current.resume()
                try await ping(current); status(true); delay = 1
                while !Task.isCancelled {
                    let message = try await current.receive()
                    guard let frame = try? PocketRelayCrypto.decode(message), frame.kind == "request" else { continue }
                    if let previous = replies[frame.id] { try await current.send(.data(previous)); continue }
                    guard let request = try? PocketRelayCrypto.open(PocketRequest.self, frame: frame, configuration: configuration) else { continue }
                    if request.operation == "watch" {
                        if watchers[frame.id] != nil { continue }
                        if watchers.count >= 8 {
                            try await reply(PocketResponse(error: "Too many live connections. Try again shortly."), frame: frame, socket: current)
                        } else {
                            watchers[frame.id] = Task { [weak self] in
                                guard let self else { return }
                                let response = await self.handler(request)
                                await self.completeWatch(response, frame: frame, socket: current)
                            }
                        }
                        continue
                    }
                    let response: PocketResponse
                    if ["pair", "send", "newChat", "stop", "approval"].contains(request.operation), try await !replayStore.claim(frame.id) {
                        response = PocketResponse(error: "This request was already handled. Refresh the conversation before trying again.")
                    } else { response = await handler(request) }
                    try await reply(response, frame: frame, socket: current, cache: request.operation != "remoteSpaceFrame")
                }
            } catch { cancelWatchers(); status(false); socket?.cancel(with: .goingAway, reason: nil); socket = nil }
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            delay = min(30, delay * 2)
        }
    }
    private func cancelWatchers() {
        for watcher in watchers.values { watcher.cancel() }
        watchers.removeAll()
    }
    private func completeWatch(_ response: PocketResponse, frame: PocketRelayFrame, socket current: URLSessionWebSocketTask) async {
        watchers.removeValue(forKey: frame.id)
        guard !Task.isCancelled, socket === current else { return }
        do { try await reply(response, frame: frame, socket: current) }
        catch { current.cancel(with: .goingAway, reason: nil) }
    }
    private func reply(_ response: PocketResponse, frame: PocketRelayFrame, socket: URLSessionWebSocketTask, cache: Bool = true) async throws {
        let sealed = try PocketRelayCrypto.seal(response, id: frame.id, kind: "response", configuration: configuration)
        let encoded = try JSONEncoder().encode(sealed)
        if cache {
            if replies.count >= 256 { replies.removeAll() }
            replies[frame.id] = encoded
        }
        try await socket.send(.data(encoded))
    }
    private func ping(_ socket: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            socket.sendPing { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
    }
}

/// Durable claims prevent an untrusted relay replaying mutations after the Mac restarts.
public actor PocketRelayReplayStore {
    private let file: URL?
    private var claims: [String: Double]
    public init(file: URL? = nil) throws {
        self.file = file
        if let file, FileManager.default.fileExists(atPath: file.path) {
            claims = try JSONDecoder().decode([String: Double].self, from: Data(contentsOf: file))
        } else { claims = [:] }
    }
    public func claim(_ id: UUID, now: Date = Date()) throws -> Bool {
        claims = claims.filter { $0.value > now.timeIntervalSince1970 - 600 }
        guard claims[id.uuidString] == nil else { return false }
        guard claims.count < 10_000 else { throw PocketRelayError("Too many recent commands. Wait before trying again.") }
        claims[id.uuidString] = now.timeIntervalSince1970
        if let file {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(claims).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return true
    }
}
