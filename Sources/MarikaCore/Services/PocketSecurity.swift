import CryptoKit
import Foundation
import Security

public struct PocketSecurity: Sendable {
    public private(set) var code: String?
    public private(set) var expiresAt = Date.distantPast
    private var tokenHash: Data?
    private var attempts = 0
    public init(token: String? = nil) { tokenHash = token.map { Data(SHA256.hash(data: Data($0.utf8))) } }
    public mutating func beginPairing(now: Date = Date()) throws -> String {
        let value = try Self.randomToken()
        code = value; expiresAt = now.addingTimeInterval(300); attempts = 0
        return value
    }
    public mutating func pair(code: String, now: Date = Date()) throws -> String {
        attempts += 1
        guard attempts <= 8, now < expiresAt, let expected = self.code, Self.equal(code, expected) else {
            throw URLError(.userAuthenticationRequired)
        }
        let token = try Self.randomToken()
        tokenHash = Data(SHA256.hash(data: Data(token.utf8)))
        self.code = nil; expiresAt = .distantPast
        return token
    }
    public func authorizes(_ token: String?) -> Bool {
        guard let token, let tokenHash, token.utf8.count <= 256 else { return false }
        let candidate = Data(SHA256.hash(data: Data(token.utf8)))
        return zip(candidate, tokenHash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    public mutating func revoke() { tokenHash = nil; code = nil; expiresAt = .distantPast }
    public static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw URLError(.cannotCreateFile) }
        return Data(bytes).base64EncodedString()
    }
    private static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

public struct PocketIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let fingerprint: String
    private struct Stored: Codable { var p12: Data; var password: String }
    public static func loadOrCreate(environment: [String: String], account: String = "pocket-tls-identity") async throws -> Self {
        if let raw = Keychain.read(account: account), let bytes = Data(base64Encoded: raw),
           let stored = try? JSONDecoder().decode(Stored.self, from: bytes) { return try unpack(stored) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("marika-pocket-tls-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let password = try PocketSecurity.randomToken()
        try Data(password.utf8).write(to: folder.appendingPathComponent("password"), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent("password").path)
        let commands = [
            ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-sha256", "-days", "3650", "-subj", "/CN=Marika Pocket"],
            ["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "identity.p12", "-passout", "file:password"]
        ]
        for args in commands {
            let result = try await Command.run(URL(fileURLWithPath: "/usr/bin/openssl"), args, workingDirectory: folder, environment: environment, timeout: 30, outputLimit: 8000)
            guard result.succeeded else { throw AgentError.launchFailed("Could not create the encrypted Pocket connection: " + result.errorOutput) }
        }
        let stored = Stored(p12: try Data(contentsOf: folder.appendingPathComponent("identity.p12")), password: password)
        let identity = try unpack(stored)
        guard Keychain.write(try JSONEncoder().encode(stored).base64EncodedString(), account: account) else { throw AgentError.launchFailed("Could not save Pocket's local TLS identity to Keychain.") }
        return identity
    }
    private static func unpack(_ stored: Stored) throws -> Self {
        var imported: CFArray?
        let status = SecPKCS12Import(stored.p12 as CFData, [kSecImportExportPassphrase: stored.password] as CFDictionary, &imported)
        guard status == errSecSuccess, let item = (imported as? [[String: Any]])?.first,
              let value = item[kSecImportItemIdentity as String] else { throw AgentError.launchFailed("Could not load Pocket's TLS identity (\(status)).") }
        let identity = value as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { throw URLError(.secureConnectionFailed) }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        return Self(identity: identity, fingerprint: fingerprint)
    }
}
