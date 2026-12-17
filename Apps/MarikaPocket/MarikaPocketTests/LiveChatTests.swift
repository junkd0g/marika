import Foundation
import Testing
@testable import MarikaPocket

@MainActor struct LiveChatTests {
    private func state(_ transport: ChatTransport) async -> AppState {
        let connection = PocketConnection(endpoint: "https://example.com/pocket", fingerprint: String(repeating: "a", count: 64), token: "fixture", name: "Test Mac")
        let state = AppState(connection: connection, client: transport)
        state.selectedSessionID = await transport.chat.id
        await state.refresh()
        return state
    }

    @Test func partialReplyIsVisibleWhileTheAgentIsStillRunning() async throws {
        let transport = ChatTransport(), state = await state(transport)
        let updates = Task { await state.runLiveUpdates() }
        defer { updates.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while state.conversation?.messages.last?.text != "A live partial reply" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.conversation?.messages.last?.text == "A live partial reply")
        #expect(state.isWorking)
        while state.conversation?.chat.phase != "idle" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.conversation?.messages.last?.text == "A live partial reply, now complete.")
        #expect(!state.isWorking)
        updates.cancel(); await updates.value
    }

    @Test func outgoingMessageAppearsImmediatelyAndReconcilesOnce() async throws {
        let transport = ChatTransport(), state = await state(transport)
        let sending = Task { await state.send("Hello from iPhone") }
        await Task.yield()
        #expect(state.visibleOutgoing?.text == "Hello from iPhone")
        #expect(state.sending)
        #expect(await sending.value)
        #expect(state.visibleOutgoing == nil)
        #expect(state.conversation?.messages.filter { $0.role == "user" && $0.text == "Hello from iPhone" }.count == 1)
    }

    @Test func failedSendLeavesNoPhantomMessage() async {
        let transport = ChatTransport(failSend: true), state = await state(transport)
        #expect(await !state.send("Try this"))
        #expect(state.visibleOutgoing == nil && !state.sending)
        #expect(state.error == "Fixture send failure")
    }

    @Test func reportsRelayOfflineSeparatelyAndKeepsTheDraft() async {
        let transport = ChatTransport(), state = await state(transport)
        guard let id = state.selectedSessionID else { Issue.record("Missing chat"); return }
        let lastSync = state.lastRefresh
        state.setDraft("Check the search bar", for: id)
        await transport.setConnectionError(PocketRelayError("The network changed."))
        await state.refresh()
        #expect(state.connectionLabel == "Reconnecting…")
        await transport.setConnectionError(PocketRelayError("The Mac is offline.", macOffline: true))
        await state.refresh()
        #expect(state.connectionLabel == "Mac offline")
        #expect(state.lastRefresh == lastSync)
        await transport.setConnectionError(nil)
        await state.refresh()
        #expect(state.connectionLabel == "Connected")
        #expect(state.draft(for: id) == "Check the search bar")
    }

    @Test func anOldWatchCannotReplaceAnotherChat() async throws {
        let transport = ChatTransport(), state = await state(transport)
        let updates = Task { await state.runLiveUpdates() }
        try await Task.sleep(for: .milliseconds(20))
        let other = UUID()
        state.selectedSessionID = other
        state.conversation = nil
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.selectedSessionID == other && state.conversation == nil)
        updates.cancel(); await updates.value
    }

    @Test func aDelayedRefreshCannotRollBackStreamedText() async throws {
        let transport = ChatTransport(), state = await state(transport)
        let updates = Task { await state.runLiveUpdates() }
        defer { updates.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while state.conversation?.version != 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await transport.useStaleReads()
        await state.refresh()
        #expect(state.conversation?.messages.last?.text == "A live partial reply, now complete.")
        #expect(state.conversation?.version == 2)
        updates.cancel(); await updates.value
    }
}

private actor ChatTransport: PocketRequesting {
    var chat = PocketChat(id: UUID(), projectID: UUID(), title: "Test chat", provider: "Codex", phase: "idle", activity: nil, updatedAt: Date())
    private var messages: [PocketMessage] = []
    private var watches = 0
    private let failSend: Bool
    private let streamID = UUID()
    private var version: UInt64 = 0
    private var staleReads = false
    private var connectionError: PocketRelayError?
    init(failSend: Bool = false) { self.failSend = failSend }
    nonisolated func close() {}
    func useStaleReads() { staleReads = true }
    func setConnectionError(_ error: PocketRelayError?) { connectionError = error }
    func call(_ request: PocketRequest) async throws -> PocketResponse {
        var response = PocketResponse()
        switch request.operation {
        case "snapshot":
            if let connectionError { throw connectionError }
            response.snapshot = PocketSnapshot(name: "Test Mac", projects: [], chats: [chat], selectedSessionID: chat.id)
        case "conversation": response.conversation = PocketConversation(chat: chat, messages: staleReads ? [] : messages, approval: nil, revision: "initial", streamID: streamID, version: staleReads ? 0 : version)
        case "send":
            try await Task.sleep(for: .milliseconds(150))
            if failSend { throw PocketError("Fixture send failure") }
            let message = PocketMessage(id: UUID().uuidString, role: "user", text: request.text!, date: Date())
            messages.append(message); response.messageID = message.id
        case "watch":
            watches += 1
            let stage = watches
            try await Task.sleep(for: stage == 1 ? .milliseconds(80) : stage == 2 ? .milliseconds(400) : .seconds(10))
            chat.phase = stage == 1 ? "running" : "idle"
            version = UInt64(stage)
            messages = [PocketMessage(id: "reply", role: "assistant", text: stage == 1 ? "A live partial reply" : "A live partial reply, now complete.", date: Date())]
            response.update = PocketConversationUpdate(current: PocketConversation(chat: chat, messages: messages, approval: nil, revision: String(stage), streamID: streamID, version: version), previous: nil)
        default: break
        }
        return response
    }
}
