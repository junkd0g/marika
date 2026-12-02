import Foundation
import Testing
@testable import MarikaCore

@MainActor struct PocketLiveTests {
    private func session() -> SessionController {
        SessionController(meta: SessionMeta(projectID: UUID(), agent: .codex)) { _ in IdleAgent() }
    }

    @Test func partialTextWakesReadersBeforeTheTurnEnds() async throws {
        let session = session()
        session.apply(.phaseChanged(.running))
        let revision = session.liveRevision
        let update = Task { await session.waitForLiveChange(after: revision) }
        await Task.yield()
        session.apply(.textDelta(id: "reply", delta: "First words", parentToolID: nil))
        #expect(await update.value)
        #expect(session.assistantText == ["First words"])
        #expect(session.isBusy && session.turnEnds.isEmpty)
        let next = session.liveRevision
        session.apply(.textDelta(id: "reply", delta: " arrive live", parentToolID: nil))
        session.flushDeltas()
        #expect(await session.waitForLiveChange(after: next))
        #expect(session.assistantText == ["First words arrive live"])
        await session.shutdown()
    }

    @Test func liveWaitsCancelAndTimeOutWithoutAChange() async {
        let session = session(), revision = session.liveRevision
        let waiting = Task { await session.waitForLiveChange(after: revision) }
        await Task.yield(); waiting.cancel()
        #expect(await !waiting.value)
        #expect(await !session.waitForLiveChange(after: revision, timeout: .milliseconds(10)))
        session.apply(.activity("Building the app"))
        #expect(await session.waitForLiveChange(after: revision))
        await session.shutdown()
    }

    @Test func updatesReplacePartialTextAndRemoveRetractedMessages() throws {
        let chat = PocketChat(id: UUID(), projectID: UUID(), title: "Live", provider: "Codex", phase: "running", activity: nil, updatedAt: Date())
        let user = PocketMessage(id: "user", role: "user", text: "Hello", date: Date())
        let partial = PocketMessage(id: "reply", role: "assistant", text: "First", date: Date())
        let previous = PocketConversation(chat: chat, messages: [user, partial], approval: nil, revision: "one")
        var final = partial; final.text = "First response"
        let current = PocketConversation(chat: chat, messages: [final], approval: nil, revision: "two", streamID: UUID(), version: 2)
        let update = PocketConversationUpdate(current: current, previous: previous)
        #expect(update.messages == [final])
        #expect(update.applying(to: previous)?.messages == [final])
        #expect(update.applying(to: previous)?.revision == "two")
        #expect(update.applying(to: previous)?.streamID == current.streamID)
        #expect(update.applying(to: previous)?.version == 2)
        let full = PocketConversationUpdate(current: current, previous: nil)
        #expect(full.applying(to: nil)?.messages == [final])
        let encoded = try JSONEncoder().encode(update)
        #expect(try JSONDecoder().decode(PocketConversationUpdate.self, from: encoded).applying(to: previous)?.messages == [final])
        var anotherChat = chat; anotherChat.id = UUID()
        #expect(update.applying(to: PocketConversation(chat: anotherChat, messages: [], approval: nil)) == nil)
    }
}
