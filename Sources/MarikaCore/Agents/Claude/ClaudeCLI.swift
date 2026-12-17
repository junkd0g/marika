import Foundation

/// Read-only queries against the installed `claude` CLI.
public enum ClaudeCLI {
    /// Asks the CLI whether it is signed in. The CLI answers with account details only; no
    /// credentials are involved.
    public static func status(executable: URL, environment: [String: String]) async -> AgentStatus {
        var status = AgentStatus(readiness: .signedOut, executable: executable)
        guard
            let result = try? await Command.run(
                executable, ["auth", "status", "--json"], environment: environment, timeout: 15),
            let json = try? JSONValue(parsing: result.stdout)
        else {
            status.readiness = .unavailable("Couldn't check the Claude Code CLI.")
            return status
        }

        if json["loggedIn"]?.bool == true {
            status.readiness = .ready
            status.account = json["email"]?.string
            status.plan = planName(json["subscriptionType"]?.string, authMethod: json["authMethod"]?.string)
        }
        return status
    }

    private static func planName(_ subscription: String?, authMethod: String?) -> String? {
        if let subscription, !subscription.isEmpty { return "\(subscription.capitalized) plan" }
        return authMethod == "claude.ai" ? "Claude plan" : "API billing"
    }

    public struct Probe: Sendable {
        public var capabilities: AgentCapabilities?
        public var rateLimit: RateLimitSnapshot?
    }

    public static func capabilities(executable: URL, environment: [String: String]) async -> AgentCapabilities? {
        await probe(executable: executable, environment: environment, includeUsage: false).capabilities
    }

    /// The CLI handles both control requests locally, without submitting a prompt.
    public static func probe(executable: URL, environment: [String: String], includeUsage: Bool) async -> Probe {
        let process = LineProcess(
            executable: executable,
            arguments: [
                "--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
                "--permission-prompt-tool", "stdio",
            ],
            environment: environment,
            workingDirectory: FileManager.default.temporaryDirectory)
        do {
            try process.start()
        } catch {
            return Probe()
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { process.terminate() }
        }
        defer { timeout.cancel(); process.terminate() }

        func write(_ subtype: String) {
            let request: JSONValue = ["type": "control_request", "request_id": .string(subtype), "request": ["subtype": .string(subtype)]]
            if let data = try? request.serialized() { process.write(data) }
        }

        write("initialize")
        var result = Probe()
        for await output in process.output {
            guard case .line(let line) = output, let frame = try? JSONValue(parsing: line),
                  frame["type"]?.string == "control_response", let reply = frame["response"] else { continue }
            let response = reply["response"]
            switch reply["request_id"]?.string {
            case "initialize":
                result.capabilities = response.map(Self.capabilities(from:))
                guard includeUsage, reply["subtype"]?.string == "success" else { return result }
                write("get_usage")
            case "get_usage":
                result.rateLimit = response.flatMap(Self.rateLimit(from:))
                return result
            default: break
            }
        }
        return result
    }

    static func rateLimit(from response: JSONValue) -> RateLimitSnapshot? {
        guard response["rate_limits_available"]?.bool == true, let limits = response["rate_limits"]?.object else { return nil }
        func window(_ value: JSONValue, id: String, label: String) -> RateLimitWindow? {
            guard let used = value["utilization"]?.double, used.isFinite, used >= 0 else { return nil }
            let reset = RateLimitWindow.resetDate(value["resets_at"])
            guard used > 0 || reset != nil else { return nil }
            return RateLimitWindow(id: id, label: label, utilization: min(used / 100, 1), resetsAt: reset)
        }
        let keys = ["five_hour", "seven_day", "seven_day_sonnet", "seven_day_opus"]
        var windows = keys.compactMap { key in limits[key].flatMap { window($0, id: key, label: ClaudeTranslator.windowLabel(key)) } }
        if let scoped = limits["model_scoped"]?.array, !scoped.isEmpty {
            windows.removeAll { $0.id == "seven_day_sonnet" || $0.id == "seven_day_opus" }
            windows += scoped.enumerated().compactMap { index, value in
                guard let name = value["display_name"]?.string, !name.isEmpty else { return nil }
                return window(value, id: "model-\(index)", label: name)
            }
        }
        guard !windows.isEmpty else { return nil }
        return RateLimitSnapshot(agent: .claude, windows: windows)
    }

    static func capabilities(from response: JSONValue) -> AgentCapabilities {
        let models = (response["models"]?.array ?? []).compactMap { model -> ModelOption? in
            guard let id = model["value"]?.string else { return nil }
            return ModelOption(
                id: id, name: model["displayName"]?.string ?? id, detail: model["description"]?.string ?? "",
                efforts: model["supportedEffortLevels"]?.array?.compactMap(\.string) ?? [])
        }
        let commands = (response["commands"]?.array ?? []).compactMap { command -> SlashCommand? in
            guard let name = command["name"]?.string else { return nil }
            return SlashCommand(
                name: name, detail: command["description"]?.string ?? "",
                argumentHint: command["argumentHint"]?.string ?? "")
        }
        return AgentCapabilities(models: models, commands: commands, version: response["claude_code_version"]?.string)
    }

    /// The environment for a Claude session under the chosen billing. In subscription mode any
    /// API key from the user's shell profile is removed, because the CLI would prefer it and
    /// quietly bill per token.
    public static func environment(base: [String: String], billing: ClaudeBilling, apiKey: String?) -> [String: String] {
        var environment = base
        // Asks the CLI for `session_state_changed` frames, the reliable end-of-turn signal.
        environment["CLAUDE_CODE_SDK_READS_SESSION_STATE"] = "1"
        environment["ANTHROPIC_API_KEY"] = nil
        environment["ANTHROPIC_AUTH_TOKEN"] = nil
        if billing == .apiKey { environment["ANTHROPIC_API_KEY"] = apiKey }
        return environment
    }
}
