import Foundation
import MarikaCore
import Observation

struct RemoteSpaceConnection: Codable, Identifiable, Sendable {
    let id: UUID
    let connection: PocketConnection

    var name: String { connection.name }
}

@MainActor
@Observable
final class RemoteSpaces {
    let host = RemoteSpaceHost()
    private(set) var connections: [RemoteSpaceConnection] = []
    private let account: String

    init(scope: String?) {
        account = "remote-space-connections" + (scope.map { "-" + $0 } ?? "")
    }

    func load() {
        guard let value = Keychain.read(account: account), let bytes = Data(base64Encoded: value),
              let saved = try? JSONDecoder().decode([RemoteSpaceConnection].self, from: bytes) else { return }
        connections = saved
    }

    func connect(_ text: String) async throws -> RemoteSpaceConnection {
        let pairing = try RemoteSpacePairingLink.parse(text)
        let transport = try RemoteSpaceTransport(endpoint: pairing.endpoint, fingerprint: pairing.fingerprint, relay: pairing.relay)
        var request = PocketRequest("pair")
        request.code = pairing.code
        request.deviceName = Host.current().localizedName ?? "Mac"
        let response: PocketResponse
        do { response = try await transport.call(request) }
        catch { await transport.close(); throw error }
        await transport.close()
        guard let token = response.token, let name = response.remoteSpaceName, !name.isEmpty,
              (pairing.relay == nil) == (response.relay == nil) else {
            throw AgentError.protocolError("The host did not confirm this Remote Space connection.")
        }
        try response.relay?.validate()
        let record = RemoteSpaceConnection(id: UUID(), connection: PocketConnection(
            endpoint: pairing.endpoint, fingerprint: pairing.fingerprint, token: token,
            name: String(name.prefix(100)), relay: response.relay))
        let replaced = connections.filter {
            guard record.connection.relay == nil else { return true }
            return $0.connection.endpoint != record.connection.endpoint
        }
        try save(replaced + [record])
        return record
    }

    func forget(_ id: UUID) throws {
        try save(connections.filter { $0.id != id })
    }

    private func save(_ records: [RemoteSpaceConnection]) throws {
        let value = records.isEmpty ? nil : try JSONEncoder().encode(records).base64EncodedString()
        guard Keychain.write(value, account: account) else {
            throw AgentError.launchFailed("Could not save the Remote Space connection in Keychain.")
        }
        connections = records
    }
}

enum RemoteSpaceTransport: Sendable {
    case direct(PocketDirectClient)
    case relay(PocketRelayClient)

    init(endpoint: String, fingerprint: String, relay: PocketRelayConfiguration?) throws {
        if let relay { self = .relay(try PocketRelayClient(configuration: relay)) }
        else {
            guard let url = URL(string: endpoint), url.scheme == "https", url.path == "/pocket",
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit) else { throw URLError(.badURL) }
            self = .direct(PocketDirectClient(endpoint: url, fingerprint: fingerprint))
        }
    }

    func call(_ request: PocketRequest) async throws -> PocketResponse {
        switch self {
        case .direct(let client): try await client.call(request)
        case .relay(let client): try await client.call(request)
        }
    }

    func close() async {
        switch self {
        case .direct(let client): client.close()
        case .relay(let client): await client.close()
        }
    }
}
