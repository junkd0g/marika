import CryptoKit
import Foundation
import Security

protocol PocketRequesting: Sendable {
    func call(_ request: PocketRequest) async throws -> PocketResponse
    func close()
}

enum PocketTransport: PocketRequesting {
    case direct(PocketClient)
    case relay(PocketRelayClient)
    init(endpoint: URL, fingerprint: String, relay: PocketRelayConfiguration?) throws {
        if let relay { self = .relay(try PocketRelayClient(configuration: relay)) }
        else { self = .direct(PocketClient(endpoint: endpoint, fingerprint: fingerprint)) }
    }
    func call(_ request: PocketRequest) async throws -> PocketResponse {
        switch self { case .direct(let client): return try await client.call(request); case .relay(let client): return try await client.call(request) }
    }
    func close() {
        switch self { case .direct(let client): client.close(); case .relay(let client): Task { await client.close() } }
    }
}

final class PocketClient: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let endpoint: URL
    let fingerprint: String
    private var session: URLSession!
    init(endpoint: URL, fingerprint: String) {
        self.endpoint = endpoint; self.fingerprint = fingerprint.lowercased()
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }
    func close() { session.invalidateAndCancel() }
    func call(_ request: PocketRequest) async throws -> PocketResponse {
        guard endpoint.scheme == "https" else { throw URLError(.secureConnectionFailed) }
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"; urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        urlRequest.httpBody = try encoder.encode(request)
        let (data, response) = try await session.data(for: urlRequest)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 2_000_000 else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(PocketResponse.self, from: data)
        if let error = result.error { throw PocketError(error) }
        return result
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == endpoint.host, let trust = challenge.protectionSpace.serverTrust,
              let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let hash = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        guard hash == fingerprint else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct PocketError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }

enum PocketKeychain {
    private static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.marika.pocket", kSecAttrAccount as String: "connection"] }
    static func read() -> PocketConnection? {
        var request = query; request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(PocketConnection.self, from: data)
    }
    static func write(_ connection: PocketConnection?) throws {
        guard let connection else { SecItemDelete(query as CFDictionary); return }
        let fields: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(connection), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else { throw PocketError("Could not save the connection securely (Keychain \(added)).") }
        } else if status != errSecSuccess { throw PocketError("Could not save the connection securely (Keychain \(status)).") }
    }
}
