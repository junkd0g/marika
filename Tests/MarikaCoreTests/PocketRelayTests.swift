import Foundation
import Testing
@testable import MarikaCore

struct PocketRelayTests {
    private actor Counter {
        var value = 0
        func next() -> Int { value += 1; return value }
    }
    private func configuration() -> PocketRelayConfiguration {
        PocketRelayConfiguration(url: "wss://relay.example.com", roomID: "00112233445566778899aabbccddeeff", accessKey: String(repeating: "a", count: 40), encryptionKey: Data(repeating: 7, count: 32))
    }
    @Test func relayRequiresEncryptedTransportAndValidKeys() throws {
        var configuration = configuration()
        try configuration.validate()
        #expect(try configuration.socketURL(role: "desktop").absoluteString == "wss://relay.example.com/connect/00112233445566778899aabbccddeeff?role=desktop")
        configuration.url = "ws://relay.example.com"
        #expect(throws: URLError.self) { try configuration.validate() }
        configuration.url = "ws://127.0.0.1:8787"
        #expect(throws: URLError.self) { try configuration.validate() }
        try configuration.validate(allowTestLoopback: true)
        configuration.encryptionKey = Data()
        #expect(throws: URLError.self) { try configuration.validate(allowTestLoopback: true) }
    }
    @Test func relayCannotReadMessagesAndTamperingFails() throws {
        let configuration = configuration(), id = UUID()
        var request = PocketRequest("send"); request.text = "private project request"; request.token = "private phone token"
        let frame = try PocketRelayCrypto.seal(request, id: id, kind: "request", configuration: configuration)
        let wire = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
        #expect(!wire.contains(request.text!) && !wire.contains(request.token!))
        #expect(try PocketRelayCrypto.open(PocketRequest.self, frame: frame, configuration: configuration).text == request.text)
        let changedID = PocketRelayFrame(id: UUID(), kind: frame.kind, data: frame.data)
        #expect(throws: (any Error).self) { try PocketRelayCrypto.open(PocketRequest.self, frame: changedID, configuration: configuration) }
        var data = frame.data; data[data.startIndex] ^= 1
        #expect(throws: (any Error).self) { try PocketRelayCrypto.open(PocketRequest.self, frame: PocketRelayFrame(id: id, kind: frame.kind, data: data), configuration: configuration) }
        var wrong = configuration; wrong.encryptionKey = Data(repeating: 8, count: 32)
        #expect(throws: (any Error).self) { try PocketRelayCrypto.open(PocketRequest.self, frame: frame, configuration: wrong) }
        wrong = configuration; wrong.roomID = String(repeating: "a", count: 32)
        #expect(throws: (any Error).self) { try PocketRelayCrypto.open(PocketRequest.self, frame: frame, configuration: wrong) }
        let expired = try PocketRelayCrypto.seal(request, id: UUID(), kind: "request", configuration: configuration, timestamp: Int64(Date().addingTimeInterval(-601).timeIntervalSince1970 * 1000))
        #expect(throws: PocketRelayError.self) { try PocketRelayCrypto.open(PocketRequest.self, frame: expired, configuration: configuration) }
    }
    @Test func mutationClaimsSurviveProcessRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("relay-replay-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("claims.json"), id = UUID()
        let first = try PocketRelayReplayStore(file: file)
        #expect(try await first.claim(id))
        let reloaded = try PocketRelayReplayStore(file: file)
        #expect(try await !reloaded.claim(id))
        #expect(try await reloaded.claim(UUID()))
    }
    @Test func relayPairingAndSavedConnectionRoundTrip() throws {
        let config = configuration()
        let pairing = PocketPairing(endpoint: config.url, fingerprint: "", code: String(repeating: "c", count: 44), expiresAt: Date().addingTimeInterval(100), sessionID: UUID(), relay: config)
        #expect(try PocketPairing.parse(pairing.link()).relay == config)
        let connection = PocketConnection(endpoint: config.url, fingerprint: "", token: "phone token", name: "Mac", relay: config)
        #expect(try JSONDecoder().decode(PocketConnection.self, from: JSONEncoder().encode(connection)).relay == config)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARIKA_RELAY_TEST_URL"] != nil))
    func actualRelayCarriesEncryptedRequestsBetweenIndependentConnections() async throws {
        var configuration = configuration()
        configuration.url = ProcessInfo.processInfo.environment["MARIKA_RELAY_TEST_URL"]!
        configuration.accessKey = ProcessInfo.processInfo.environment["MARIKA_RELAY_TEST_KEY"]!
        configuration.roomID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let counter = Counter()
        let host = try PocketRelayHost(configuration: configuration, allowTestLoopback: true) { request in
            _ = await counter.next()
            var response = PocketResponse(); response.token = request.text; return response
        }
        await host.start()
        try await Task.sleep(for: .seconds(1))
        let client = try PocketRelayClient(configuration: configuration, allowTestLoopback: true)
        defer { Task { await client.close(); await host.stop() } }
        var request = PocketRequest("send"); request.text = "encrypted round trip"
        let response = try await client.call(request)
        #expect(response.token == request.text)
        var wrongKey = configuration; wrongKey.accessKey = String(repeating: "x", count: 40)
        let unauthorized = try PocketRelayClient(configuration: wrongKey, allowTestLoopback: true)
        await #expect(throws: (any Error).self) { try await unauthorized.call(request) }
        await unauthorized.close()
        var otherRoom = configuration; otherRoom.roomID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let isolated = try PocketRelayClient(configuration: otherRoom, allowTestLoopback: true)
        await #expect(throws: (any Error).self) { try await isolated.call(request) }
        await isolated.close()
        #expect(await counter.value == 1)
        let transport = URLSession(configuration: .ephemeral)
        let socket = transport.webSocketTask(with: try PocketRelayCrypto.request(configuration: configuration, role: "phone"))
        socket.resume()
        let replay = try JSONEncoder().encode(PocketRelayCrypto.seal(request, id: UUID(), kind: "request", configuration: configuration))
        try await socket.send(.data(replay)); _ = try await socket.receive()
        try await socket.send(.data(replay)); _ = try await socket.receive()
        #expect(await counter.value == 2)
        socket.cancel(with: .normalClosure, reason: nil); transport.invalidateAndCancel()
        await client.close(); await host.stop()
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARIKA_RELAY_TEST_URL"] != nil))
    func liveWatchDoesNotBlockMessagesOnTheSameRelay() async throws {
        var configuration = configuration()
        configuration.url = ProcessInfo.processInfo.environment["MARIKA_RELAY_TEST_URL"]!
        configuration.accessKey = ProcessInfo.processInfo.environment["MARIKA_RELAY_TEST_KEY"]!
        configuration.roomID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let host = try PocketRelayHost(configuration: configuration, allowTestLoopback: true) { request in
            if request.operation == "watch" { try? await Task.sleep(for: .seconds(2)) }
            var response = PocketResponse(); response.token = request.operation; return response
        }
        await host.start(); try await Task.sleep(for: .seconds(1))
        let client = try PocketRelayClient(configuration: configuration, allowTestLoopback: true)
        defer { Task { await client.close(); await host.stop() } }
        let watching = Task { try await client.call(PocketRequest("watch")) }
        try await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        let sent = try await client.call(PocketRequest("send"))
        #expect(sent.token == "send")
        #expect(started.duration(to: .now) < .seconds(1), "A pending live watch must not block sending or stopping")
        #expect(try await watching.value.token == "watch")
        await client.close(); await host.stop()
    }

}
