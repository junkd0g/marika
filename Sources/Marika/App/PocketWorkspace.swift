import AppKit
import CryptoKit
import MarikaCore
import Observation

@MainActor @Observable final class PocketWorkspace {
    var endpoint: String?
    var pairing: PocketPairing?
    var deviceName: String?
    var lastSeen: Date?
    var error: String?
    var starting = false
    var host = ""
    var relayConnected = false
    var relayURL = ""
    @ObservationIgnored private var server: PocketServer?
    @ObservationIgnored private var relayHost: PocketRelayHost?
    @ObservationIgnored private var pairingRelayHost: PocketRelayHost?
    @ObservationIgnored private var pairingGeneration = UUID()
    @ObservationIgnored private var relayReplayStore: PocketRelayReplayStore?
    @ObservationIgnored private var relayConfiguration: PocketRelayConfiguration?
    @ObservationIgnored private var security = PocketSecurity()
    @ObservationIgnored private var fingerprint = ""
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var replies: [UUID: PocketResponse] = [:]
    @ObservationIgnored private var recentConversations: [String: PocketConversation] = [:]
    @ObservationIgnored private var conversationRevisions: [String] = []
    @ObservationIgnored private var credentialAccount = "pocket-device-token"
    @ObservationIgnored private var identityAccount = "pocket-tls-identity"
    @ObservationIgnored private var relayAccount = "pocket-relay-configuration"
    #if DEBUG
    var relayTestLoopback = false
    #endif
    private var allowsRelayTestLoopback: Bool {
        #if DEBUG
        relayTestLoopback
        #else
        false
        #endif
    }

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MARIKA_DEMO"] == "1" {
            credentialAccount = "fixture-pocket-token-\(ProcessInfo.processInfo.processIdentifier)"
            identityAccount = "fixture-pocket-tls-\(ProcessInfo.processInfo.processIdentifier)"
            relayAccount = "fixture-pocket-relay-\(ProcessInfo.processInfo.processIdentifier)"
            return
        }
        #endif
        let token = Keychain.read(account: credentialAccount)
        security = PocketSecurity(token: token)
        if token != nil { deviceName = "Paired iPhone" }
        if let value = Self.savedRelay(account: relayAccount) { relayConfiguration = value; relayURL = value.url }
    }

    static func savedRelay(account: String = "pocket-relay-configuration") -> PocketRelayConfiguration? {
        guard let raw = Keychain.read(account: account), let data = Data(base64Encoded: raw) else { return nil }
        return try? JSONDecoder().decode(PocketRelayConfiguration.self, from: data)
    }
    func configureRelay(url: String, accessKey: String, model: AppModel) async {
        do {
            var configuration = relayConfiguration ?? PocketRelayConfiguration(url: url, roomID: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), accessKey: accessKey, encryptionKey: Data())
            if configuration.encryptionKey.isEmpty { configuration.encryptionKey = Data(base64Encoded: try PocketSecurity.randomToken())! }
            configuration.url = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            configuration.accessKey = accessKey.isEmpty ? configuration.accessKey : accessKey
            try configuration.validate(allowTestLoopback: allowsRelayTestLoopback)
            guard Keychain.write(try JSONEncoder().encode(configuration).base64EncodedString(), account: relayAccount) else { throw PocketRelayError("Could not save relay credentials to Keychain.") }
            stop(); relayConfiguration = configuration; relayURL = configuration.url
            model.setPreferences { var settings = $0.pocket ?? PocketSettings(); settings.connectionMode = .internet; $0.pocket = settings }
            await pair(model: model)
        } catch { self.error = error.localizedDescription }
    }

    func start(model: AppModel) async {
        guard model.workspace.preferences.pocket?.enabled == true, server == nil, relayHost == nil, !starting else { return }
        starting = true; error = nil
        let version = generation
        defer { starting = false }
        do {
            if model.workspace.preferences.pocket?.connectionMode != .local {
                guard let configuration = relayConfiguration else { throw PocketRelayError("Set up an internet relay to connect Pocket from any network.") }
                try configuration.validate(allowTestLoopback: allowsRelayTestLoopback)
                if relayReplayStore == nil { relayReplayStore = try PocketRelayReplayStore(file: model.store.root.appendingPathComponent("pocket-relay-claims.json")) }
                let host = try PocketRelayHost(configuration: configuration, allowTestLoopback: allowsRelayTestLoopback, replayStore: relayReplayStore, status: { [weak self] connected in
                    Task { @MainActor in if self?.generation == version { self?.relayConnected = connected } }
                }) { [weak self, weak model] request in
                    guard let self, let model else { return PocketResponse(error: "Marika is closing.") }
                    guard request.operation != "pair" else { return PocketResponse(error: "Use the current pairing code.") }
                    return await self.handle(request, model: model)
                }
                relayHost = host; endpoint = configuration.url
                await host.start()
                return
            }
            let address = host.isEmpty ? PocketServer.localAddresses().first : host
            guard let address else { throw AgentError.launchFailed("Connect this Mac to Wi-Fi or Ethernet, then try again.") }
            let identity = try await PocketIdentity.loadOrCreate(environment: model.toolEnvironment, account: identityAccount)
            guard generation == version, model.workspace.preferences.pocket?.enabled == true else { return }
            let server = try PocketServer(host: address, identity: identity) { [weak self, weak model] request in
                guard let self, let model else { return PocketResponse(error: "Marika is closing.") }
                return await self.handle(request, model: model)
            }
            let endpoint = try await server.start()
            guard generation == version else { server.stop(); return }
            self.server = server; self.endpoint = endpoint; fingerprint = identity.fingerprint
        } catch { self.error = error.localizedDescription }
    }
    func stop() {
        recentConversations.removeAll(); conversationRevisions.removeAll()
        generation = UUID(); server?.stop(); server = nil; endpoint = nil; pairing = nil; relayConnected = false
        let old = relayHost; relayHost = nil
        if let old { Task { await old.stop() } }
        let oldPairing = pairingRelayHost; pairingRelayHost = nil; pairingGeneration = UUID()
        if let oldPairing { Task { await oldPairing.stop() } }
    }
    func pair(model: AppModel) async {
        await start(model: model)
        guard let endpoint else { return }
        do {
            let code = try security.beginPairing()
            var pairingConfiguration: PocketRelayConfiguration?
            if model.workspace.preferences.pocket?.connectionMode != .local, var temporary = relayConfiguration {
                temporary.roomID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                temporary.encryptionKey = Data(base64Encoded: try PocketSecurity.randomToken())!
                if let old = pairingRelayHost { await old.stop() }
                let version = UUID(); pairingGeneration = version
                let relay = try PocketRelayHost(configuration: temporary, allowTestLoopback: allowsRelayTestLoopback, replayStore: relayReplayStore) { [weak self, weak model] request in
                    guard let self, let model, request.operation == "pair" else { return PocketResponse(error: "This channel only accepts pairing.") }
                    let result = await self.handle(request, model: model)
                    if result.token != nil {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(2))
                            guard let self, self.pairingGeneration == version else { return }
                            await self.pairingRelayHost?.stop(); self.pairingRelayHost = nil
                        }
                    }
                    return result
                }
                pairingRelayHost = relay; await relay.start(); pairingConfiguration = temporary
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(300))
                    guard let self, self.pairingGeneration == version else { return }
                    await self.pairingRelayHost?.stop(); self.pairingRelayHost = nil; self.pairing = nil
                }
            }
            pairing = PocketPairing(endpoint: endpoint, fingerprint: fingerprint, code: code, expiresAt: security.expiresAt,
                                    sessionID: model.selectedSession?.id, relay: pairingConfiguration)
        } catch { self.error = error.localizedDescription }
    }
    func revoke(model: AppModel? = nil) {
        security.revoke(); pairing = nil; deviceName = nil; lastSeen = nil; replies.removeAll()
        if !Keychain.write(nil, account: credentialAccount) { error = "Could not remove the saved phone credential." }
        if let model, relayConfiguration != nil { Task { try? await rotateRelay(model: model) } }
    }

    private func rotateRelay(model: AppModel) async throws {
        guard var configuration = relayConfiguration else { return }
        configuration.roomID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        configuration.encryptionKey = Data(base64Encoded: try PocketSecurity.randomToken())!
        guard Keychain.write(try JSONEncoder().encode(configuration).base64EncodedString(), account: relayAccount) else { throw PocketRelayError("Could not rotate the private connection.") }
        let old = relayHost; relayHost = nil; await old?.stop()
        relayConfiguration = configuration; relayConnected = false
        await start(model: model)
    }

    func handle(_ request: PocketRequest, model: AppModel) async -> PocketResponse {
        guard !model.isShuttingDown, model.workspace.preferences.pocket?.enabled == true else { return PocketResponse(error: "Pocket access is disabled on this Mac.") }
        do {
            if request.operation == "pair" {
                let token = try security.pair(code: request.code ?? "")
                guard Keychain.write(token, account: credentialAccount) else { security.revoke(); throw AgentError.launchFailed("Could not save the paired phone in Keychain.") }
                if model.workspace.preferences.pocket?.connectionMode != .local { try await rotateRelay(model: model) }
                deviceName = String((request.deviceName ?? "iPhone").prefix(80)); pairing = nil; lastSeen = Date()
                var response = PocketResponse(); response.token = token; response.snapshot = snapshot(model)
                response.relay = model.workspace.preferences.pocket?.connectionMode == .local ? nil : relayConfiguration
                return response
            }
            guard security.authorizes(request.token) else { return PocketResponse(error: "Pair this phone with Marika again.") }
            lastSeen = Date()
            let allowed = Set(model.workspace.preferences.pocket?.projectIDs ?? [])
            if request.operation == "snapshot" { var response = PocketResponse(); response.snapshot = snapshot(model); return response }
            if request.operation == "newChat" {
                guard let id = request.projectID, allowed.contains(id), let project = model.project(id: id) else { throw AgentError.launchFailed("This project is not shared with Pocket.") }
                if let id = request.requestID, let previous = replies[id] { return previous }
                let chat = model.newSession(in: project)
                var response = PocketResponse(); response.sessionID = chat.id
                remember(response, for: request.requestID)
                return response
            }
            guard let id = request.sessionID, let meta = model.workspace.sessions.first(where: { $0.id == id }), allowed.contains(meta.projectID) else {
                throw AgentError.launchFailed("This conversation is not shared with Pocket.")
            }
            await model.open(id)
            guard model.workspace.preferences.pocket?.enabled == true, security.authorizes(request.token),
                  model.workspace.preferences.pocket?.projectIDs.contains(meta.projectID) == true,
                  let controller = model.controllers[id] else { throw AgentError.launchFailed("The conversation is unavailable.") }
            if request.operation == "send" {
                guard let requestID = request.requestID else { throw AgentError.launchFailed("The message needs a request identifier.") }
                if let previous = replies[requestID] { return previous }
                let text = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.utf8.count <= 32_000 else { throw AgentError.launchFailed("Send a message under 32 KB.") }
                guard !controller.isBusy else { throw AgentError.launchFailed("This agent is working. Wait for it to finish or stop it first.") }
                let previousIDs = Set(controller.items.map(\.id))
                controller.send(UserInput(text: text))
                guard let sent = controller.items.last(where: { item in
                    if case .user = item.content { return !previousIDs.contains(item.id) }; return false
                }) else { throw AgentError.launchFailed("The agent could not accept this message. Check its permissions on your Mac.") }
                var response = PocketResponse(); response.sessionID = id; response.messageID = sent.id
                remember(response, for: requestID)
                _ = await model.save()
                return response
            }
            if request.operation == "stop" { controller.interrupt(); return PocketResponse() }
            if request.operation == "approval" {
                guard let approval = controller.pendingApproval, approval.id == request.approvalID else { throw AgentError.launchFailed("This approval has already changed. Refresh the conversation.") }
                switch request.decision {
                case "deny": controller.answer(approval, with: .deny)
                case "allow":
                    guard approval.kind == .tool else { throw AgentError.launchFailed("Answer plans and questions on your Mac.") }
                    controller.answer(approval, with: .allow())
                default: throw AgentError.launchFailed("Choose allow once or deny.")
                }
                return PocketResponse()
            }
            if request.operation == "watch" { return try await watch(request, controller: controller, model: model) }
            guard request.operation == "conversation" else { throw AgentError.launchFailed("Unknown Pocket action.") }
            var response = PocketResponse(); response.conversation = try conversation(controller, model: model)
            return response
        } catch { return PocketResponse(error: error.localizedDescription) }
    }

    private func watch(_ request: PocketRequest, controller: SessionController, model: AppModel) async throws -> PocketResponse {
        let version = generation, deadline = ContinuousClock.now + .seconds(8)
        while true {
            try Task.checkCancellation()
            guard generation == version, !model.isShuttingDown, model.workspace.preferences.pocket?.enabled == true,
                  security.authorizes(request.token), model.controllers[controller.id] === controller,
                  model.workspace.sessions.contains(where: { $0.id == controller.id }),
                  model.workspace.preferences.pocket?.projectIDs.contains(controller.meta.projectID) == true else {
                throw AgentError.launchFailed("This conversation is no longer shared with Pocket.")
            }
            let observed = controller.liveRevision
            let current = try conversation(controller, model: model)
            if current.revision != request.revision {
                var response = PocketResponse()
                response.update = PocketConversationUpdate(current: current, previous: request.revision.flatMap { recentConversations[$0] })
                return response
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero, await controller.waitForLiveChange(after: observed, timeout: remaining) else {
                try Task.checkCancellation()
                var response = PocketResponse(); response.unchanged = true; return response
            }
            // Coalesce token bursts while still delivering partial replies during the turn.
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    private func conversation(_ controller: SessionController, model: AppModel) throws -> PocketConversation {
        var messages = controller.items.suffix(100).compactMap { item -> PocketMessage? in
            let role: String, text: String
            switch item.content {
            case .user(let value, _): role = "user"; text = value
            case .assistant(let value): role = "assistant"; text = value
            case .tool(let tool): role = "tool"; text = "\(tool.title) · \(tool.status.rawValue)\n" + String(tool.output.suffix(2000))
            case .notice(let notice): role = "notice"; text = notice.text
            default: return nil
            }
            return PocketMessage(id: item.id, role: role, text: String(decoding: Data(text.utf8.suffix(12_000)), as: UTF8.self), date: item.date)
        }
        var bytes = messages.reduce(0) { $0 + $1.text.utf8.count }
        while bytes > 180_000, messages.count > 1 { bytes -= messages.removeFirst().text.utf8.count }
        let approval = controller.pendingApproval.map { PocketApproval(id: $0.id, title: $0.title,
            detail: String(($0.detail + "\n" + $0.notes.joined(separator: "\n")).prefix(16_000)), canApprove: $0.kind == .tool) }
        var result = PocketConversation(chat: chat(controller.meta, model: model), messages: messages, approval: approval)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = .sortedKeys
        let revision = SHA256.hash(data: try encoder.encode(result)).map { String(format: "%02x", $0) }.joined()
        result.revision = revision
        result.streamID = controller.liveID; result.version = controller.liveRevision
        if recentConversations[revision] == nil {
            if conversationRevisions.count >= 32 { recentConversations.removeValue(forKey: conversationRevisions.removeFirst()) }
            recentConversations[revision] = result; conversationRevisions.append(revision)
        }
        return result
    }
    private func remember(_ response: PocketResponse, for id: UUID?) {
        guard let id else { return }
        if replies.count > 256 { replies.removeAll() }
        replies[id] = response
    }
    private func chat(_ meta: SessionMeta, model: AppModel) -> PocketChat {
        let controller = model.controllers[meta.id]
        return PocketChat(id: meta.id, projectID: meta.projectID, title: meta.title, provider: meta.agent.shortName,
                          phase: controller?.phase.rawValue ?? "idle", activity: controller?.activity, updatedAt: meta.updatedAt)
    }
    private func snapshot(_ model: AppModel) -> PocketSnapshot {
        let ids = Set(model.workspace.preferences.pocket?.projectIDs ?? [])
        let projects = model.workspace.projects.filter { ids.contains($0.id) }.map { PocketProject(id: $0.id, name: $0.name) }
        let sessions = model.workspace.sessions.filter { ids.contains($0.projectID) }.sorted { $0.updatedAt > $1.updatedAt }.prefix(250).map { chat($0, model: model) }
        let selected = model.selectedSession.flatMap { ids.contains($0.projectID) ? $0.id : nil }
        return PocketSnapshot(name: Host.current().localizedName ?? "Marika on Mac", projects: projects, chats: sessions, selectedSessionID: selected)
    }
}

extension AppModel {
    func setPocketEnabled(_ enabled: Bool) {
        setPreferences {
            var settings = $0.pocket ?? PocketSettings()
            settings.enabled = enabled
            if settings.projectIDs.isEmpty, let project = selectedProject { settings.projectIDs = [project.id] }
            $0.pocket = settings
        }
        if enabled { Task { await pocket.pair(model: self) } }
        else { pocket.stop() }
    }
}
