import AppKit
import MarikaCore

/// Local, explicit USB provisioning. Connection credentials are never compiled into the app.
enum PocketDeviceSetup {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("--prepare-pocket-device") || ProcessInfo.processInfo.arguments.contains("--configure-pocket-relay") }
    @MainActor static func prepare() async throws {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--configure-pocket-relay"), arguments.indices.contains(index + 2) {
            let url = arguments[index + 1]
            let accessKey = try String(contentsOfFile: arguments[index + 2], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            var configuration = try PocketWorkspace.savedRelay() ?? PocketRelayConfiguration(url: url, roomID: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), accessKey: accessKey, encryptionKey: Data(base64Encoded: PocketSecurity.randomToken())!)
            configuration.url = url; configuration.accessKey = accessKey
            try configuration.validate()
            guard Keychain.write(try JSONEncoder().encode(configuration).base64EncodedString(), account: "pocket-relay-configuration") else { throw PocketRelayError("Could not save the relay configuration.") }
            return
        }
        guard let index = arguments.firstIndex(of: "--prepare-pocket-device"), arguments.indices.contains(index + 2),
              let projectID = UUID(uuidString: arguments[index + 2]) else { throw AgentError.launchFailed("Provide output path and project UUID.") }
        let output = URL(fileURLWithPath: arguments[index + 1])
        guard output.isFileURL, let relay = PocketWorkspace.savedRelay() else { throw AgentError.launchFailed("Configure the internet relay in Pocket settings before preparing the phone.") }
        try relay.validate()
        let token = try Keychain.read(account: "pocket-device-token") ?? PocketSecurity.randomToken()
        guard Keychain.write(token, account: "pocket-device-token") else { throw AgentError.launchFailed("Could not store the phone credential.") }
        let connection = PocketConnection(endpoint: relay.url, fingerprint: "", token: token,
                                          name: Host.current().localizedName ?? "Marika on Mac", relay: relay)
        try JSONEncoder().encode(connection).write(to: output, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        UserDefaults.standard.set([projectID.uuidString], forKey: "PocketPendingSharedProjects")
        UserDefaults.standard.synchronize()
    }
}
