import Foundation
import Observation
import UIKit
import UserNotifications

@MainActor @Observable final class AppState {
    var connection: PocketConnection?
    var snapshot: PocketSnapshot?
    var conversation: PocketConversation?
    var selectedSessionID: UUID?
    var error: String?
    var connecting = false
    var sending = false
    var outgoing: PocketMessage?
    var lastRefresh: Date?
    var connected = false
    private var macOffline = false
    private var drafts: [UUID: String] = [:]
    @ObservationIgnored private var storesDrafts = false
    var connectionID = UUID()
    var workflowAlerts = UserDefaults.standard.bool(forKey: "workflowAlerts")
    var workflowAlertError: String?
    private var client: (any PocketRequesting)?
    private var refreshing = false
    private var liveSupported = true
    private var lastSnapshotRefresh = Date.distantPast
    private var outgoingSessionID: UUID?
    private var outgoingServerID: String?
    private var outgoingPreviousIDs = Set<String>()

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-chat") {
            let fixture = LiveChatFixture()
            client = fixture
            connection = PocketConnection(endpoint: "https://fixture.invalid/pocket", fingerprint: "", token: "fixture", name: "UI test Mac")
            snapshot = PocketSnapshot(name: "UI test Mac", projects: [], chats: [fixture.chat], selectedSessionID: fixture.chat.id)
            selectedSessionID = fixture.chat.id
            conversation = PocketConversation(chat: fixture.chat, messages: fixture.history, approval: nil, revision: "0")
            connected = true
            return
        }
        #endif
        let provisioned = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("MarikaConnection.json")
        if let data = try? Data(contentsOf: provisioned), let saved = try? JSONDecoder().decode(PocketConnection.self, from: data),
           (saved.relay != nil || (URL(string: saved.endpoint)?.scheme == "https" && saved.fingerprint.count == 64)), !saved.token.isEmpty {
            do { try PocketKeychain.write(saved); try FileManager.default.removeItem(at: provisioned) }
            catch { self.error = error.localizedDescription }
        }
        if !ProcessInfo.processInfo.arguments.contains("--ui-testing"), let saved = PocketKeychain.read(), let endpoint = URL(string: saved.endpoint) {
            do { client = try PocketTransport(endpoint: endpoint, fingerprint: saved.fingerprint, relay: saved.relay); connection = saved }
            catch { self.error = "Pair with your Mac again to restore the connection." }
        }
        storesDrafts = !ProcessInfo.processInfo.arguments.contains("--ui-testing")
        if connection != nil, storesDrafts, let data = try? Data(contentsOf: Self.draftFile) {
            drafts = (try? JSONDecoder().decode([UUID: String].self, from: data)) ?? [:]
        }
    }

    /// Injected transports exercise the same live-update loop without credentials or networking.
    init(connection: PocketConnection, client: any PocketRequesting) {
        self.connection = connection; self.client = client
    }

    var visibleOutgoing: PocketMessage? { outgoingSessionID == selectedSessionID ? outgoing : nil }
    var isWorking: Bool { sending || (conversation != nil && conversation?.chat.phase != "idle") }
    var connectionLabel: String { connected ? "Connected" : macOffline ? "Mac offline" : "Reconnecting…" }

    private static var draftFile: URL { URL.applicationSupportDirectory.appendingPathComponent("PocketDrafts.json") }

    func draft(for id: UUID) -> String { drafts[id] ?? "" }

    func setDraft(_ text: String, for id: UUID) {
        let value = text.isEmpty ? nil : text
        guard drafts[id] != value else { return }
        drafts[id] = value
        if storesDrafts, let data = try? JSONEncoder().encode(drafts) {
            try? FileManager.default.createDirectory(at: Self.draftFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: Self.draftFile, options: [.atomic, .completeFileProtection])
        }
    }

    private func clearDrafts() {
        drafts.removeAll()
        if storesDrafts { try? FileManager.default.removeItem(at: Self.draftFile) }
    }

    func pair(_ url: URL) async {
        guard !connecting else { return }
        connecting = true; error = nil
        defer { connecting = false }
        do {
            let pairing = try PocketPairing.parse(url)
            guard pairing.expiresAt > Date() else { throw PocketError("This pairing code expired. Generate a new one on your Mac.") }
            guard let endpoint = URL(string: pairing.endpoint) else { throw PocketError("Invalid pairing link.") }
            let newClient = try PocketTransport(endpoint: endpoint, fingerprint: pairing.fingerprint, relay: pairing.relay)
            let response: PocketResponse
            do {
                var request = PocketRequest("pair"); request.code = pairing.code; request.deviceName = UIDevice.current.name
                response = try await newClient.call(request)
            } catch { newClient.close(); throw error }
            guard let token = response.token, let snapshot = response.snapshot else { newClient.close(); throw PocketError("The Mac returned an incomplete connection.") }
            let privateRelay = response.relay ?? pairing.relay
            let saved = PocketConnection(endpoint: privateRelay?.url ?? pairing.endpoint, fingerprint: pairing.fingerprint, token: token, name: snapshot.name, relay: privateRelay)
            do { try PocketKeychain.write(saved) } catch { newClient.close(); throw error }
            client?.close()
            if privateRelay != pairing.relay {
                newClient.close()
                client = try PocketTransport(endpoint: URL(string: saved.endpoint)!, fingerprint: saved.fingerprint, relay: privateRelay)
            } else { client = newClient }
            connection = saved; self.snapshot = snapshot; connectionID = UUID(); liveSupported = true
            conversation = nil; selectedSessionID = nil; clearOutgoing(); clearDrafts()
            markConnected()
            if let id = pairing.sessionID, snapshot.chats.contains(where: { $0.id == id }) { selectedSessionID = id }
            await refresh()
        } catch { self.error = friendly(error) }
    }

    func refresh() async {
        guard !refreshing, client != nil else { return }
        refreshing = true
        let epoch = connectionID, selected = selectedSessionID
        defer { refreshing = false }
        do {
            let response = try await call(PocketRequest("snapshot"))
            guard epoch == connectionID else { return }
            snapshot = response.snapshot; lastSnapshotRefresh = Date()
            markConnected()
            if let selected, selectedSessionID == selected {
                var request = PocketRequest("conversation"); request.sessionID = selected
                let value = try await call(request).conversation
                guard epoch == connectionID, selectedSessionID == selected, let value else { return }
                apply(value)
            }
        } catch is CancellationError {} catch {
            if epoch == connectionID { markDisconnected(error) }
        }
    }

    /// A pending watch returns when the Mac has new text/activity, or after an idle heartbeat.
    func runLiveUpdates() async {
        let epoch = connectionID, selected = selectedSessionID
        while !Task.isCancelled, epoch == connectionID, selected == selectedSessionID, client != nil {
            do {
                if let selected {
                    if liveSupported {
                        var request = PocketRequest("watch"); request.sessionID = selected
                        request.revision = conversation?.chat.id == selected ? conversation?.revision : nil
                        let response = try await call(request)
                        try Task.checkCancellation()
                        guard epoch == connectionID, selected == selectedSessionID else { return }
                        if let update = response.update, update.chat.id == selected {
                            if let value = update.applying(to: conversation) { apply(value) }
                            else { conversation?.revision = nil }
                        } else if response.unchanged != true { liveSupported = false }
                        markConnected()
                    } else {
                        var request = PocketRequest("conversation"); request.sessionID = selected
                        if let value = try await call(request).conversation, epoch == connectionID, selected == selectedSessionID { apply(value); markConnected() }
                        try await Task.sleep(for: isWorking ? .milliseconds(250) : .seconds(1))
                    }
                    if Date().timeIntervalSince(lastSnapshotRefresh) > 12 {
                        let response = try await call(PocketRequest("snapshot"))
                        guard epoch == connectionID else { return }
                        snapshot = response.snapshot; lastSnapshotRefresh = Date()
                    }
                } else {
                    await refresh()
                    try await Task.sleep(for: .seconds(2))
                }
            } catch is CancellationError { return }
            catch {
                guard epoch == connectionID, selected == selectedSessionID else { return }
                if friendly(error).contains("Unknown Pocket action") { liveSupported = false; continue }
                markDisconnected(error)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func open(_ id: UUID) async {
        if selectedSessionID != id { conversation = nil; selectedSessionID = id }
        await refresh()
    }

    func send(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !text.isEmpty, let id = selectedSessionID else { return false }
        let epoch = connectionID, requestID = UUID()
        sending = true; error = nil
        outgoing = PocketMessage(id: "outgoing-" + requestID.uuidString, role: "user", text: text, date: Date())
        outgoingSessionID = id; outgoingServerID = nil; outgoingPreviousIDs = Set(conversation?.messages.map(\.id) ?? [])
        defer { sending = false }
        do {
            var request = PocketRequest("send"); request.sessionID = id; request.text = text; request.requestID = requestID
            let response = try await call(request)
            guard epoch == connectionID else { return false }
            outgoingServerID = response.messageID
            reconcileOutgoing()
            await refresh()
            return true
        } catch {
            if epoch == connectionID { clearOutgoing(); self.error = friendly(error) }
            return false
        }
    }

    func newChat(_ projectID: UUID) async {
        do {
            var request = PocketRequest("newChat"); request.projectID = projectID; request.requestID = UUID()
            if let id = try await call(request).sessionID { await open(id) }
        } catch { self.error = friendly(error) }
    }
    func action(_ operation: String, decision: String? = nil, answers: [String: [String]]? = nil,
                plan: String? = nil, approvalID: String? = nil) async {
        guard let id = selectedSessionID else { return }
        do {
            var request = PocketRequest(operation); request.sessionID = id; request.decision = decision
            request.approvalID = approvalID ?? conversation?.approval?.id; request.answers = answers; request.text = plan
            _ = try await call(request); await refresh()
        } catch { self.error = friendly(error) }
    }
    func review(_ id: UUID) async throws -> PocketReview {
        var request = PocketRequest("review")
        request.sessionID = id
        guard let review = try await call(request).review else {
            throw NSError(domain: "MarikaPocket", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Review is unavailable on this Mac."])
        }
        return review
    }
    func reviewWorkflow(_ run: PocketWorkflow, decision: String? = nil) async throws -> PocketWorkflowReview {
        let epoch = connectionID
        var request = PocketRequest(decision == nil ? "workflow" : "workflowAction")
        request.projectID = run.projectID
        request.workflowRunID = run.id
        request.decision = decision
        request.revision = run.revision
        guard let result = try await call(request).workflow, epoch == connectionID, result.workflow.id == run.id else {
            throw PocketError("This workflow is no longer available.")
        }
        if let i = snapshot?.workflows?.firstIndex(where: { $0.id == run.id }) { snapshot?.workflows?[i] = result.workflow }
        return result
    }

    func requestWorkflowAlerts() async {
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                throw PocketError("Enable notifications for Marika Pocket in iPhone Settings.")
            }
            workflowAlertError = nil
            UIApplication.shared.registerForRemoteNotifications()
        } catch { workflowAlertError = friendly(error) }
    }

    func configureWorkflowAlerts(token: String?) async {
        let epoch = connectionID
        do {
            var request = PocketRequest("workflowAlerts"); request.pushToken = token
            _ = try await call(request)
            guard epoch == connectionID else { return }
            workflowAlerts = token != nil
            UserDefaults.standard.set(workflowAlerts, forKey: "workflowAlerts")
            workflowAlertError = nil
        } catch { if epoch == connectionID { workflowAlertError = friendly(error) } }
    }

    func disconnect() {
        if workflowAlerts, let client, let token = connection?.token {
            Task {
                var request = PocketRequest("workflowAlerts"); request.token = token
                _ = try? await client.call(request)
                client.close()
            }
        } else { client?.close() }
        connectionID = UUID(); client = nil; connection = nil; snapshot = nil; conversation = nil
        workflowAlerts = false; workflowAlertError = nil
        UserDefaults.standard.set(false, forKey: "workflowAlerts")
        selectedSessionID = nil; connected = false; macOffline = false; lastRefresh = nil; error = nil
        clearOutgoing(); clearDrafts()
        try? PocketKeychain.write(nil)
    }
    private func apply(_ value: PocketConversation) {
        guard value.chat.id == selectedSessionID else { return }
        if let current = conversation, let streamID = current.streamID, streamID == value.streamID,
           let version = current.version, let incoming = value.version, incoming < version { return }
        conversation = value
        if let index = snapshot?.chats.firstIndex(where: { $0.id == value.chat.id }) { snapshot?.chats[index] = value.chat }
        reconcileOutgoing()
    }
    private func reconcileOutgoing() {
        guard let outgoing, outgoingSessionID == conversation?.chat.id else { return }
        if conversation?.messages.contains(where: {
            $0.id == outgoingServerID || ($0.role == "user" && $0.text == outgoing.text && !outgoingPreviousIDs.contains($0.id))
        }) == true { clearOutgoing() }
    }
    private func clearOutgoing() { outgoing = nil; outgoingSessionID = nil; outgoingServerID = nil; outgoingPreviousIDs.removeAll() }
    private func markConnected() { connected = true; macOffline = false; error = nil; lastRefresh = Date() }
    private func markDisconnected(_ error: Error) {
        connected = false
        macOffline = (error as? PocketRelayError)?.macOffline == true
        self.error = friendly(error)
    }
    private func call(_ request: PocketRequest) async throws -> PocketResponse {
        guard let client, let connection else { throw PocketError("Connect to Marika on your Mac first.") }
        var request = request; request.token = connection.token
        return try await client.call(request)
    }
    private func friendly(_ error: Error) -> String {
        if let error = error as? PocketError { return error.message }
        if let error = error as? PocketRelayError { return error.message }
        return "Couldn’t reach your Mac. Keep Marika open and both devices connected to the internet. \(error.localizedDescription)"
    }
}
