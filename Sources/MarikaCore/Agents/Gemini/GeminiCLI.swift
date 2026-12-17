import Foundation

/// Google's Antigravity CLI keeps ownership of authentication and model availability.
public enum GeminiCLI {
    public static let installURL = URL(string: "https://antigravity.google/docs/getting-started?tab=cli")!

    public struct Probe: Sendable {
        public var status: AgentStatus
        public var capabilities: AgentCapabilities?
        public var rateLimit: RateLimitSnapshot?
    }

    public static func probe(executable: URL, environment: [String: String]) async -> Probe {
        var status = AgentStatus(readiness: .checking, executable: executable)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("marika-gemini-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false) }
        catch { return Probe(status: AgentStatus(readiness: .unavailable(error.localizedDescription), executable: executable)) }
        defer { try? FileManager.default.removeItem(at: directory) }

        let launch = AgentLaunch(executable: executable, environment: environment, workingDirectory: directory,
                                 settings: AgentSettings())
        let connection = connection(for: launch, inbound: { _ in })
        var capabilities: AgentCapabilities?
        do {
            try await connection.start()
            let server = try await initialize(connection)
            status.version = server["agentInfo"]?["version"]?.string
            let session = try await connection.request("session/new", ["cwd": .string(directory.path), "mcpServers": []], timeout: .seconds(12))
            guard let id = session["sessionId"]?.string, !id.isEmpty else {
                throw AgentError.protocolError("Antigravity did not return a session ID.")
            }
            status.readiness = .ready
            capabilities = GeminiOptions(session).capabilities
            capabilities?.version = status.version
            if server["agentCapabilities"]?["sessionCapabilities"]?["close"]?.object != nil {
                _ = try? await connection.request("session/close", ["sessionId": .string(id)], timeout: .seconds(2))
            }
        } catch {
            status.readiness = isAuthenticationError(error) ? .signedOut : .unavailable(error.localizedDescription)
        }
        await connection.close()
        let rateLimit = status.readiness == .ready
            ? await planUsage(executable: executable, version: status.version, environment: environment, directory: directory) : nil
        return Probe(status: status, capabilities: capabilities, rateLimit: rateLimit)
    }

    private static func planUsage(executable: URL, version: String?, environment: [String: String], directory: URL) async -> RateLimitSnapshot? {
        guard let version = version.flatMap(ReleaseVersion.init), version >= ReleaseVersion("1.5.22")!,
              environment["GEMINI_API_KEY"]?.isEmpty != false,
              let result = try? await Command.run(executable, ["usage", "--json"], workingDirectory: directory,
                                                  environment: environment, timeout: 10, outputLimit: 1_048_576),
              result.status == 0, let payload = try? JSONValue(parsing: result.stdout) else { return nil }
        return rateLimit(from: payload)
    }

    static func rateLimit(from payload: JSONValue) -> RateLimitSnapshot? {
        let groups = payload["command"]?["data"]?["groups"]?.array ?? []
        let windows = groups.enumerated().flatMap { index, group -> [RateLimitWindow] in
            let name = group["name"]?.string ?? "Antigravity"
            let buckets = group["buckets"]?.array ?? []
            return buckets.enumerated().compactMap { bucketIndex, bucket in
                guard let remaining = bucket["remaining_fraction"]?.double, (0...1).contains(remaining),
                      let period = bucket["window"]?.string else { return nil }
                let label: String
                switch period {
                case "5h": label = "5-hour limit"
                case "weekly": label = "Weekly limit"
                default: return nil
                }
                return RateLimitWindow(id: "\(index)-\(bucketIndex)", label: name + " · " + label, utilization: 1 - remaining,
                                       resetsAt: RateLimitWindow.resetDate(bucket["reset_time"]))
            }
        }
        return windows.isEmpty ? nil : RateLimitSnapshot(agent: .gemini, windows: windows)
    }

    static func isAuthenticationError(_ error: Error) -> Bool {
        (error as? CodexConnection.RPCError)?.code == -32000
            && error.localizedDescription.localizedCaseInsensitiveContains("auth")
    }

    static func connection(for launch: AgentLaunch, inbound: @escaping CodexConnection.Inbound) -> CodexConnection {
        var arguments = ["acp", "--sandbox"]
        if launch.projectMCP.values.contains(where: { $0["url"]?.string != nil }) { arguments.append("--process-per-session") }
        return CodexConnection(executable: launch.executable, environment: launch.environment,
                               workingDirectory: launch.workingDirectory, arguments: arguments,
                               appendServerArgument: false, serverName: "Antigravity", versionedFrames: true, inbound: inbound)
    }

    static func initialize(_ connection: CodexConnection) async throws -> JSONValue {
        let result = try await connection.request("initialize", [
            "protocolVersion": 1, "clientCapabilities": [:],
            "clientInfo": ["name": "marika", "title": "Marika", "version": .string(marikaCoreVersion)],
        ], timeout: .seconds(12))
        guard result["protocolVersion"]?.int == 1 else {
            throw AgentError.protocolError("This Antigravity CLI version does not support ACP v1.")
        }
        return result
    }
}

/// Supports ACP's unified config options and the older mode/model response fields.
struct GeminiOptions {
    var config: [JSONValue]
    var legacyModes: JSONValue?
    var legacyModels: JSONValue?

    init(_ result: JSONValue) {
        config = result["configOptions"]?.array ?? []
        legacyModes = result["modes"]
        legacyModels = result["models"]
    }

    func option(_ category: String) -> JSONValue? {
        config.first { ($0["category"]?.string == category || $0["id"]?.string == category)
            && $0["type"]?.string == "select" }
    }

    static func choices(_ option: JSONValue?) -> [JSONValue] {
        (option?["options"]?.array ?? []).flatMap { $0["options"]?.array ?? [$0] }
    }

    var model: String? { option("model")?["currentValue"]?.string ?? legacyModels?["currentModelId"]?.string }

    var capabilities: AgentCapabilities {
        let entries = Self.choices(option("model")) + (legacyModels?["availableModels"]?.array ?? [])
        let thought = option("thought_level") ?? option("thinking_level")
        let efforts = Self.choices(thought).compactMap { $0["value"]?.string }
        var seen = Set<String>()
        return AgentCapabilities(models: entries.compactMap { entry in
            guard let id = entry["value"]?.string ?? entry["modelId"]?.string, seen.insert(id).inserted else { return nil }
            return ModelOption(id: id, name: entry["name"]?.string ?? id, detail: entry["description"]?.string ?? "",
                               efforts: efforts, isDefault: id == model, defaultEffort: thought?["currentValue"]?.string)
        })
    }
}
