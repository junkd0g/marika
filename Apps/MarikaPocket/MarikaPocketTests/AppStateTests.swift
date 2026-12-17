import Foundation
import Testing
@testable import MarikaPocket

struct AppStateTests {
    @Test func pairingRequiresHTTPSAndCertificatePin() throws {
        var pairing = PocketPairing(endpoint: "https://192.168.1.2:8768/pocket", fingerprint: String(repeating: "a", count: 64), code: String(repeating: "b", count: 44), expiresAt: Date().addingTimeInterval(60), sessionID: UUID())
        #expect(try PocketPairing.parse(pairing.link()).sessionID == pairing.sessionID)
        pairing.endpoint = "http://192.168.1.2:8768/pocket"
        #expect(throws: URLError.self) { try PocketPairing.parse(pairing.link()) }
    }
    @Test func protocolPreservesConversationTextAndIDs() throws {
        var request = PocketRequest("send"); request.sessionID = UUID(); request.requestID = UUID(); request.text = "Fix the current project"
        let decoded = try JSONDecoder().decode(PocketRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded.text == request.text && decoded.sessionID == request.sessionID && decoded.requestID == request.requestID)
    }
    @Test func internetPairingUsesEncryptedRelayWithoutLANAddress() throws {
        let relay = PocketRelayConfiguration(url: "wss://relay.example.com", roomID: String(repeating: "a", count: 32), accessKey: String(repeating: "b", count: 40), encryptionKey: Data(repeating: 3, count: 32))
        let pairing = PocketPairing(endpoint: relay.url, fingerprint: "", code: String(repeating: "c", count: 44), expiresAt: Date().addingTimeInterval(60), sessionID: UUID(), relay: relay)
        #expect(try PocketPairing.parse(pairing.link()).relay == relay)
        var request = PocketRequest("send"); request.text = "Private phone message"
        let frame = try PocketRelayCrypto.seal(request, id: UUID(), kind: "request", configuration: relay)
        #expect(try PocketRelayCrypto.open(PocketRequest.self, frame: frame, configuration: relay).text == request.text)
    }
}
