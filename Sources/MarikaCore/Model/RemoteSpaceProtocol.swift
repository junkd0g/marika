import Foundation

public enum RemoteSpacePairingLink {
    public static func link(for pairing: PocketPairing) throws -> URL {
        guard var link = URLComponents(url: try pairing.link(), resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        link.scheme = "marika-remote-space"
        guard let url = link.url else { throw URLError(.badURL) }
        return url
    }

    public static func parse(_ text: String, now: Date = Date()) throws -> PocketPairing {
        guard text.utf8.count < 10_000,
              var link = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              link.scheme == "marika-remote-space", link.host == "pair", link.user == nil, link.password == nil,
              link.path.isEmpty, link.fragment == nil else { throw URLError(.badURL) }
        link.scheme = "marika-pocket"
        guard let url = link.url else { throw URLError(.badURL) }
        let pairing = try PocketPairing.parse(url)
        guard pairing.expiresAt > now else { throw AgentError.launchFailed("This pairing link expired. Create a new one on the host Mac.") }
        return pairing
    }
}
