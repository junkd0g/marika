import CryptoKit
import Foundation
import MarikaCore

actor PocketPush {
    private let key: P256.Signing.PrivateKey
    private let team: String
    private let keyID: String
    private let topic: String
    private let host: String
    private var jwt: (token: String, issued: Date)?

    private init(key: P256.Signing.PrivateKey, team: String, keyID: String, topic: String, sandbox: Bool) {
        self.key = key; self.team = team; self.keyID = keyID; self.topic = topic
        host = sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
    }

    static func configured(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> PocketPush? {
        guard let keyPath = environment["MARIKA_POCKET_APNS_KEY_FILE"], keyPath.hasPrefix("/"),
              let keyID = environment["MARIKA_POCKET_APNS_KEY_ID"], let team = environment["MARIKA_POCKET_APNS_TEAM_ID"],
              [keyID, team].allSatisfy({ $0.count == 10 && $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) } }),
              let topic = environment["MARIKA_POCKET_APNS_TOPIC"], topic.range(of: #"^[A-Za-z0-9.-]{1,200}$"#, options: .regularExpression) != nil,
              let pem = try? String(contentsOfFile: keyPath, encoding: .utf8),
              let parsed = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { return nil }
        return PocketPush(key: parsed, team: team, keyID: keyID, topic: topic,
                          sandbox: environment["MARIKA_POCKET_APNS_ENVIRONMENT"] != "production")
    }

    static func validDeviceToken(_ token: String) -> Bool {
        token.utf8.count <= 512 && token.utf8.count >= 32 && token.utf8.count.isMultiple(of: 2)
            && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func sendApprovalAlert(to deviceToken: String) async throws {
        guard Self.validDeviceToken(deviceToken),
              let url = URL(string: "https://" + host + "/3/device/" + deviceToken) else { return }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("bearer " + (try signedToken()), forHTTPHeaderField: "authorization")
        request.setValue(topic, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue("10", forHTTPHeaderField: "apns-priority")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"aps":{"alert":{"title":"Marika Pocket","body":"A workflow is waiting for review."},"sound":"default"}}"#.utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AgentError.launchFailed("Apple rejected the workflow alert. Check the push profile and credentials.")
        }
    }

    private func signedToken() throws -> String {
        let now = Date()
        if let jwt, now.timeIntervalSince(jwt.issued) < 2_700 { return jwt.token }
        func encode(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID])
        let claims = try JSONSerialization.data(withJSONObject: ["iss": team, "iat": Int(now.timeIntervalSince1970)])
        let body = encode(header) + "." + encode(claims)
        let token = body + "." + encode(try key.signature(for: Data(body.utf8)).rawRepresentation)
        jwt = (token, now)
        return token
    }
}
