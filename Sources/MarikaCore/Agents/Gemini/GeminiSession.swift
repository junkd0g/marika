import Foundation

/// Adapts Antigravity's ACP v1 server to Marika's conversation and approval events.
public actor GeminiSession: AgentSession {
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let launch: AgentLaunch
    private var settings: AgentSettings
    private var connection: CodexConnection?
    private var generation = UUID()
    private var conversationID: String?
    private var options = GeminiOptions([:])
    private var defaultModel: String?
    private var defaultEffort: String?
    private var mode: String?
    private var imagesSupported = false
    private var instructionsPending = true
    private var isSending = false
    private var isClosed = false
    private var stopRequested = false
    private var turnID: String?
    private var stopWatchdog: Task<Void, Never>?
    private var pending: [String: Permission] = [:]
    private var tools: [String: ToolCall] = [:]
    private var textID = ""
    private var thoughtID = ""

    private struct Permission {
        let rpcID: JSONValue
        let allowOnce: String
        let rejectOnce: String?
    }

    public init(launch: AgentLaunch) {
        self.launch = launch
        settings = launch.settings
        conversationID = launch.conversationID
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    public func update(settings: AgentSettings) { self.settings = settings }
    public func hasActiveTurn() -> Bool { turnID != nil }

    public func send(_ input: UserInput) async throws {
        guard !isClosed else { throw CancellationError() }
        guard !isSending, turnID == nil else { throw AgentError.protocolError("Wait for Gemini to finish the current turn.") }
        isSending = true
        stopRequested = false
        defer { isSending = false }

        try await launch.preflight?()
        try checkCanSend()
        let connection = try await connect()
        let settings = settings
        guard let conversationID else { throw AgentError.protocolError("Antigravity did not open a conversation.") }
        try await configure(settings, session: conversationID, connection: connection)
        try checkCanSend()

        var prompt: [JSONValue] = []
        if instructionsPending, !launch.projectInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            prompt.append(Self.text("Project instructions:\n" + launch.projectInstructions))
        }
        if !input.text.isEmpty { prompt.append(Self.text(input.text)) }
        if !input.images.isEmpty, !imagesSupported {
            throw AgentError.launchFailed("This Antigravity CLI does not accept images. Remove the attachments or update the CLI.")
        }
        for image in input.images {
            let data = try Data(contentsOf: URL(fileURLWithPath: image.path), options: .mappedIfSafe)
            prompt.append(["type": "image", "mimeType": .string(image.mediaType), "data": .string(data.base64EncodedString())])
        }
        try checkCanSend()
        let id = UUID().uuidString
        turnID = id
        textID = id + "-text"
        thoughtID = id + "-thought"
        instructionsPending = false
        continuation.yield(.conversationStarted(id: conversationID, model: options.model ?? settings.model))
        continuation.yield(.modeInForce(settings.mode.supported(by: .gemini)))
        continuation.yield(.phaseChanged(.running))

        Task {
            if stopRequested { await finish(id); return }
            do {
                let result = try await connection.request("session/prompt", [
                    "sessionId": .string(conversationID), "prompt": .array(prompt),
                ], timeout: .seconds(3_600))
                await finish(id, result: result)
            } catch {
                await finish(id, error: error)
            }
        }
    }

    public func interrupt() async {
        guard turnID != nil || isSending else { return }
        stopRequested = true
        guard let id = turnID, let conversationID, let connection, stopWatchdog == nil else { return }
        stopWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            await self?.forceStop(id)
        }
        await connection.notify("session/cancel", ["sessionId": .string(conversationID)])
        await cancelPermissions(using: connection)
    }

    public func answer(requestID: String, decision: ApprovalDecision) async {
        guard let request = pending.removeValue(forKey: requestID), let connection else { return }
        if decision == .deny {
            await interrupt()
            await connection.respond(to: request.rpcID, result: Self.permissionOutcome(nil))
            continuation.yield(.approvalCancelled(id: requestID))
            return
        }
        let option: String?
        if case .allow = decision { option = request.allowOnce }
        else { option = request.rejectOnce }
        await connection.respond(to: request.rpcID, result: Self.permissionOutcome(option))
    }

    public func shutdown() async {
        guard !isClosed else { return }
        isClosed = true
        await interrupt()
        await dropConnection()
        stopWatchdog?.cancel()
        continuation.finish()
    }

    private func checkCanSend() throws {
        try Task.checkCancellation()
        guard !isClosed, !stopRequested else { throw CancellationError() }
    }

    private func connect() async throws -> CodexConnection {
        if let connection { return connection }
        let generation = self.generation
        let connection = GeminiCLI.connection(for: launch) { [weak self] message in
            await self?.receive(message, generation: generation)
        }
        self.connection = connection
        do {
            try await connection.start()
            let server = try await GeminiCLI.initialize(connection)
            try checkCanSend()
            let capabilities = server["agentCapabilities"]
            let features = capabilities?["sessionCapabilities"]
            let cwd = launch.workingDirectory.path
            var params: [String: JSONValue] = [
                "cwd": .string(cwd), "mcpServers": .array(try mcpServers(capabilities?["mcpCapabilities"])),
            ]
            if features?["additionalDirectories"]?.object != nil, !launch.additionalDirectories.isEmpty {
                params["additionalDirectories"] = .array(launch.additionalDirectories.map { .string($0.path) })
            } else if !launch.additionalDirectories.isEmpty {
                throw AgentError.launchFailed("Update Antigravity CLI to use Gemini with this project’s additional folders.")
            }
            let instructions = launch.projectInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
            let offersSystemPrompt = features?["systemPrompt"]?.object != nil
            if offersSystemPrompt, !instructions.isEmpty {
                params["systemPrompt"] = ["mode": "append", "content": .array([Self.text(instructions)])]
            }
            let result: JSONValue
            if let conversationID {
                let method: String
                if features?["resume"]?.object != nil { method = "session/resume" }
                else if capabilities?["loadSession"]?.bool == true { method = "session/load" }
                else { throw AgentError.protocolError("This Antigravity CLI cannot resume the saved Gemini conversation. Update it or start a new chat.") }
                params["sessionId"] = .string(conversationID)
                result = try await connection.request(method, .object(params))
            } else {
                result = try await connection.request("session/new", .object(params))
                guard let id = result["sessionId"]?.string, !id.isEmpty else {
                    throw AgentError.protocolError("Antigravity did not return a session ID.")
                }
                conversationID = id
            }
            try checkCanSend()
            guard self.generation == generation else { throw AgentError.protocolError("Antigravity disconnected during setup.") }
            imagesSupported = capabilities?["promptCapabilities"]?["image"]?.bool == true
            options = GeminiOptions(result)
            if defaultModel == nil { defaultModel = options.model }
            defaultEffort = thoughtOption?["currentValue"]?.string
            mode = options.option("mode")?["currentValue"]?.string ?? options.legacyModes?["currentModeId"]?.string
            instructionsPending = !offersSystemPrompt
            return connection
        } catch {
            await dropConnection()
            if GeminiCLI.isAuthenticationError(error) {
                throw AgentError.launchFailed("Sign in to Gemini in Settings or run agy acp --login in Terminal, then retry.")
            }
            throw error
        }
    }

    private var thoughtOption: JSONValue? { options.option("thought_level") ?? options.option("thinking_level") }

    private func configure(_ settings: AgentSettings, session: String, connection: CodexConnection) async throws {
        if let model = settings.model ?? defaultModel, model != "default", model != options.model {
            if let option = options.option("model") {
                try await set(option, to: model, session: session, connection: connection)
            } else {
                let result = try await connection.request("session/set_model", ["sessionId": .string(session), "modelId": .string(model)])
                if let models = result["models"] { options.legacyModels = models }
                else if var models = options.legacyModels?.object {
                    models["currentModelId"] = .string(model)
                    options.legacyModels = .object(models)
                }
            }
            defaultEffort = thoughtOption?["currentValue"]?.string
        }
        if let option = thoughtOption, let effort = settings.effort ?? defaultEffort,
           effort != option["currentValue"]?.string,
           GeminiOptions.choices(option).contains(where: { $0["value"]?.string == effort }) {
            try await set(option, to: effort, session: session, connection: connection)
        }

        let wanted: String
        switch settings.mode.supported(by: .gemini) {
        case .acceptEdits: wanted = "accept-edits"
        case .plan: wanted = "plan"
        default: wanted = "default"
        }
        if let current = options.option("mode")?["currentValue"]?.string { mode = current }
        if mode != wanted {
            if let option = options.option("mode") {
                try await set(option, to: wanted, session: session, connection: connection)
            } else {
                _ = try await connection.request("session/set_mode", ["sessionId": .string(session), "modeId": .string(wanted)])
            }
            mode = wanted
        }
        continuation.yield(.capabilities(options.capabilities))
    }

    private func set(_ option: JSONValue, to value: String, session: String, connection: CodexConnection) async throws {
        guard let id = option["id"]?.string else { throw AgentError.protocolError("Antigravity reported an invalid configuration option.") }
        let result = try await connection.request("session/set_config_option", [
            "sessionId": .string(session), "configId": .string(id), "value": .string(value),
        ])
        guard let config = result["configOptions"]?.array,
              config.first(where: { $0["id"]?.string == id })?["currentValue"]?.string == value else {
            throw AgentError.protocolError("Antigravity did not apply the selected \(option["name"]?.string ?? id).")
        }
        options.config = config
    }

    private func mcpServers(_ capabilities: JSONValue?) throws -> [JSONValue] {
        func entries(_ fields: [String: JSONValue], value: String) -> JSONValue {
            .array(fields.keys.sorted().compactMap { name in
                fields[name]?.string.map { ["name": .string(name), value: .string($0)] }
            })
        }
        var servers = launch.projectMCP
        if let browser = launch.browser {
            servers["marika_browser"] = ["command": .string(browser.executable.path),
                                         "env": .object(browser.environment.mapValues(JSONValue.string))]
        }
        return try servers.keys.sorted().map { name in
            let server = servers[name] ?? [:]
            if let command = server["command"]?.string {
                return ["name": .string(name), "command": .string(command), "args": server["args"] ?? [],
                        "env": entries(server["env"]?.object ?? [:], value: "value")]
            }
            let type = server["type"]?.string == "sse" ? "sse" : "http"
            // Antigravity supports HTTP with --process-per-session, even when the server omits mcpCapabilities.
            guard type == "http" || capabilities?[type]?.bool == true, let url = server["url"]?.string else {
                throw AgentError.launchFailed("This Antigravity CLI does not support the transport for MCP server \(name).")
            }
            return ["name": .string(name), "type": .string(type), "url": .string(url),
                    "headers": entries(server["headers"]?.object ?? [:], value: "value")]
        }
    }

    private func dropConnection() async {
        let connection = connection
        self.connection = nil
        generation = UUID()
        if let connection {
            await cancelPermissions(using: connection)
            await connection.close()
        }
    }

    private func forceStop(_ id: String) async {
        guard turnID == id else { return }
        await dropConnection()
        await finish(id)
    }

    private func finish(_ id: String, result: JSONValue = [:], error: Error? = nil) async {
        guard turnID == id, !isClosed else { return }
        stopWatchdog?.cancel()
        stopWatchdog = nil
        let stopReason = result["stopReason"]?.string
        let outcome: TurnSummary.Outcome
        let message: String?
        if stopRequested || stopReason == "cancelled" {
            outcome = .interrupted; message = nil
        } else if let error {
            outcome = .failed; message = error.localizedDescription
        } else if stopReason == "end_turn" {
            outcome = .completed; message = nil
        } else {
            outcome = .failed; message = "Gemini stopped: " + (stopReason ?? "no reason reported").replacingOccurrences(of: "_", with: " ")
        }
        await cancelPermissions(using: connection)
        guard turnID == id, !isClosed else { return }
        for var tool in tools.values where !tool.status.isFinished {
            tool.status = outcome == .interrupted ? .cancelled : .failed
            tool.finishedAt = Date()
            continuation.yield(.tool(tool))
        }
        tools.removeAll()
        turnID = nil
        var summary = TurnSummary(outcome: outcome, message: message)
        let usage = result["usage"]
        let amount = ModelUsage(model: options.model, inputTokens: usage?["inputTokens"]?.int,
                                outputTokens: usage?["outputTokens"]?.int, cachedInputTokens: usage?["cachedReadTokens"]?.int)
        if amount.hasTokens {
            summary.inputTokens = amount.inputTokens
            summary.outputTokens = amount.outputTokens
            summary.usage = TurnUsage(agent: .gemini, conversationID: conversationID, model: options.model, models: [amount])
        }
        continuation.yield(.turnFinished(summary))
        continuation.yield(.phaseChanged(.idle))
    }

    private func cancelPermissions(using connection: CodexConnection?) async {
        let requests = pending
        pending.removeAll()
        for (id, permission) in requests {
            continuation.yield(.approvalCancelled(id: id))
            await connection?.respond(to: permission.rpcID, result: Self.permissionOutcome(nil))
        }
    }

    private static func permissionOutcome(_ id: String?) -> JSONValue {
        guard let id else { return ["outcome": ["outcome": "cancelled"]] }
        return ["outcome": ["outcome": "selected", "optionId": .string(id)]]
    }

    private static func text(_ text: String) -> JSONValue { ["type": "text", "text": .string(text)] }

    private func receive(_ message: CodexConnection.Message, generation: UUID) async {
        guard generation == self.generation, let connection else { return }
        switch message {
        case .notification("session/update", let params):
            guard let update = params["update"], params["sessionId"]?.string == conversationID, turnID != nil else { return }
            handle(update)
        case .request(let id, "session/request_permission", let params):
            guard !stopRequested, turnID != nil, params["sessionId"]?.string == conversationID,
                  let toolCall = params["toolCall"], let tool = updateTool(toolCall) else {
                await connection.respond(to: id, result: Self.permissionOutcome(nil))
                return
            }
            let choices = params["options"]?.array ?? []
            func choice(_ kind: String) -> String? {
                choices.first { $0["kind"]?.string == kind }?["optionId"]?.string
            }
            guard let allowOnce = choice("allow_once") else {
                await connection.respond(to: id, result: Self.permissionOutcome(choice("reject_once")))
                return
            }
            let key = UUID().uuidString
            pending[key] = Permission(rpcID: id, allowOnce: allowOnce, rejectOnce: choice("reject_once"))
            continuation.yield(.approvalRequested(ApprovalRequest(id: key, toolCallID: tool.id, toolKind: tool.kind,
                title: tool.title, detail: tool.detail, diff: tool.diff, input: tool.input,
                workingDirectory: launch.workingDirectory.path)))
        case .request(let id, _, _):
            await connection.respondWithError(to: id, code: -32601, message: "Marika does not handle this ACP request.")
        case .exited:
            self.connection = nil
            self.generation = UUID()
        default: break
        }
    }

    private func handle(_ update: JSONValue) {
        switch update["sessionUpdate"]?.string {
        case "agent_message_chunk":
            if let text = update["content"]?["text"]?.string { continuation.yield(.textDelta(id: textID, delta: text, parentToolID: nil)) }
        case "agent_thought_chunk":
            if let text = update["content"]?["text"]?.string { continuation.yield(.thinkingDelta(id: thoughtID, delta: text, parentToolID: nil)) }
        case "tool_call", "tool_call_update":
            if update["sessionUpdate"]?.string == "tool_call" {
                textID = UUID().uuidString
                thoughtID = UUID().uuidString
            }
            _ = updateTool(update)
        case "plan":
            let todos = (update["entries"]?.array ?? []).compactMap { entry -> TodoItem? in
                guard let text = entry["content"]?.string else { return nil }
                let status: TodoItem.Status = switch entry["status"]?.string {
                case "completed": .completed
                case "in_progress": .inProgress
                default: .pending
                }
                return TodoItem(text: text, status: status)
            }
            continuation.yield(.todosUpdated(todos))
        case "config_option_update":
            if let config = update["configOptions"]?.array { options.config = config }
            mode = options.option("mode")?["currentValue"]?.string ?? mode
        default: break
        }
    }

    @discardableResult
    private func updateTool(_ value: JSONValue) -> ToolCall? {
        guard let id = value["toolCallId"]?.string, let turnID else { return nil }
        let key = turnID + "-" + id
        var tool = tools[key] ?? ToolCall(id: key, name: "Gemini", kind: .other, title: "Gemini tool", detail: "")
        if let title = value["title"]?.string { tool.title = title; tool.name = title }
        if let kind = value["kind"]?.string {
            tool.kind = switch kind {
            case "execute": .shell
            case "read": .read
            case "edit", "delete", "move": .edit
            case "search": .search
            case "fetch": .web
            default: .other
            }
        }
        if let input = value["rawInput"], !input.isNull {
            tool.input = input
            if let command = input["command"]?.string { tool.detail = command }
        }
        if let locations = value["locations"]?.array?.compactMap({ $0["path"]?.string }), !locations.isEmpty {
            let paths = locations.joined(separator: "\n")
            if tool.detail.isEmpty { tool.detail = paths }
        }
        if let content = value["content"]?.array {
            tool.output = content.compactMap { $0["content"]?["text"]?.string }.joined(separator: "\n")
            tool.diff = content.compactMap { block in
                guard block["type"]?.string == "diff", let path = block["path"]?.string,
                      let new = block["newText"]?.string else { return nil }
                if let old = block["oldText"]?.string { return DiffFile(path: path, replacing: old, with: new) }
                return DiffFile(path: path, newContent: new)
            }
        }
        let wasFinished = tool.status.isFinished
        if value["status"]?.string == "completed" { tool.status = .succeeded }
        if value["status"]?.string == "failed" { tool.status = .failed }
        if !wasFinished, tool.status.isFinished { tool.finishedAt = Date() }
        tools[key] = tool
        continuation.yield(.tool(tool))
        if !wasFinished, tool.status == .succeeded, tool.kind == .edit || tool.kind == .shell {
            continuation.yield(.filesChanged)
        }
        return tool
    }
}
