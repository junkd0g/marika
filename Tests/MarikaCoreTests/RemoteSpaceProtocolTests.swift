import Foundation
import Testing
@testable import MarikaCore

struct RemoteSpaceProtocolTests {
    @Test func remoteLinksAreDistinctAndExpire() throws {
        let now = Date()
        let pairing = PocketPairing(endpoint: "https://192.168.1.2:8768/pocket", fingerprint: String(repeating: "a", count: 64),
                                    code: String(repeating: "a", count: 32), expiresAt: now.addingTimeInterval(300), sessionID: nil)
        let link = try RemoteSpacePairingLink.link(for: pairing)
        #expect(try RemoteSpacePairingLink.parse(link.absoluteString, now: now).code == pairing.code)
        #expect(throws: (any Error).self) {
            _ = try RemoteSpacePairingLink.parse(try pairing.link().absoluteString, now: now)
        }
        #expect(throws: (any Error).self) {
            _ = try RemoteSpacePairingLink.parse(link.absoluteString, now: now.addingTimeInterval(301))
        }
    }

    @Test func inputRejectsOutOfWindowAndOversizedEvents() {
        var click = RemoteSpaceInput(.leftDown)
        click.x = 0.5; click.y = 0.75
        #expect(click.isValid)
        click.x = -0.1
        #expect(!click.isValid)
        click.x = .infinity
        #expect(!click.isValid)

        var key = RemoteSpaceInput(.keyDown)
        key.keyCode = 7; key.characters = "x"; key.unmodifiedCharacters = "x"
        #expect(key.isValid)
        key.characters = String(repeating: "x", count: 300)
        #expect(!key.isValid)
        key.characters = "x"
        key.modifiers = 0x400000
        #expect(!key.isValid)
    }
}
