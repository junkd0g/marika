import Foundation
import Testing
@testable import MarikaCore

struct PocketTests {
    @Test func pairingExpiresIsSingleUseAndCanBeRevoked() throws {
        let now = Date()
        var access = PocketSecurity()
        let code = try access.beginPairing(now: now)
        #expect(!access.authorizes(code))
        #expect(throws: URLError.self) { try access.pair(code: "wrong", now: now) }
        let token = try access.pair(code: code, now: now)
        #expect(access.authorizes(token))
        #expect(!access.authorizes("wrong"))
        #expect(throws: URLError.self) { try access.pair(code: code, now: now) }
        access.revoke()
        #expect(!access.authorizes(token))
        let expired = try access.beginPairing(now: now)
        #expect(throws: URLError.self) { try access.pair(code: expired, now: now.addingTimeInterval(301)) }
    }
    @Test func guessesInvalidatePairingCode() throws {
        var access = PocketSecurity()
        let code = try access.beginPairing()
        for _ in 0..<8 { _ = try? access.pair(code: "bad") }
        #expect(throws: URLError.self) { try access.pair(code: code) }
    }
    @Test func pairingRoundTripsAndRejectsPlaintext() throws {
        var pairing = PocketPairing(endpoint: "https://192.168.1.10:8768/pocket", fingerprint: String(repeating: "a", count: 64), code: String(repeating: "k", count: 44), expiresAt: Date(timeIntervalSince1970: 1_900_000_000), sessionID: UUID())
        #expect(try PocketPairing.parse(pairing.link()).sessionID == pairing.sessionID)
        pairing.endpoint = "http://192.168.1.10:8768/pocket"
        #expect(throws: URLError.self) { try PocketPairing.parse(pairing.link()) }
        #expect(throws: URLError.self) { try PocketPairing.parse(URL(string: "https://example.com")!) }
    }
    @Test func listenerOnlyBindsPrivateIPv4() {
        #expect(PocketServer.isLocalAddress("192.168.1.10"))
        #expect(PocketServer.isLocalAddress("10.0.0.1"))
        #expect(PocketServer.isLocalAddress("172.16.4.2"))
        #expect(!PocketServer.isLocalAddress("8.8.8.8"))
        #expect(!PocketServer.isLocalAddress("0.0.0.0"))
        #expect(!PocketServer.isLocalAddress("192.168.0.999"))
    }
}
