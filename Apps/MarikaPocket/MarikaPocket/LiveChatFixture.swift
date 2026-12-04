#if DEBUG
import Foundation

/// Deterministic UI-test transport. Never used for a paired connection.
actor LiveChatFixture: PocketRequesting {
    nonisolated let chat: PocketChat
    nonisolated let history: [PocketMessage]
    private var sentAt: Date?
    private var userMessage: PocketMessage?

    init() {
        chat = PocketChat(id: UUID(), projectID: UUID(), title: "Live chat test", provider: "Codex", phase: "idle", activity: nil, updatedAt: Date())
        history = (1...12).map { index in
            PocketMessage(id: "history-\(index)", role: index.isMultiple(of: 2) ? "assistant" : "user",
                          text: "Earlier message \(index). This conversation stays readable while the next answer arrives.", date: Date())
        }
    }
    nonisolated func close() {}
    func call(_ request: PocketRequest) async throws -> PocketResponse {
        var result = PocketResponse()
        switch request.operation {
        case "snapshot":
            result.snapshot = PocketSnapshot(name: "UI test Mac", projects: [PocketProject(id: chat.projectID, name: "Test project")], chats: [current().chat], selectedSessionID: chat.id)
        case "conversation": result.conversation = current()
        case "send":
            sentAt = Date(); userMessage = PocketMessage(id: "sent", role: "user", text: request.text ?? "", date: Date())
            try await Task.sleep(for: .milliseconds(350))
            result.messageID = "sent"
        case "watch":
            for _ in 0..<10 {
                let value = current()
                if request.revision != value.revision {
                    result.update = PocketConversationUpdate(current: value, previous: nil); return result
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            result.unchanged = true
        case "stop": sentAt = Date().addingTimeInterval(-10)
        default: break
        }
        return result
    }
    private func current() -> PocketConversation {
        var chat = chat, messages = history
        var stage = 0
        if let sentAt, let userMessage {
            messages.append(userMessage)
            let elapsed = Date().timeIntervalSince(sentAt)
            stage = elapsed < 0.6 ? 1 : elapsed < 4 ? 2 : elapsed < 10 ? 3 : 4
            chat.phase = stage == 4 ? "idle" : "running"
            if stage == 1 { chat.activity = "Reading your message…" }
            if stage >= 2 {
                let text = stage == 2 ? "This reply is arriving" : stage == 3 ? "This reply is arriving live, while the agent is still working." : "This reply is arriving live, while the agent is still working. Now it is complete."
                messages.append(PocketMessage(id: "reply", role: "assistant", text: text, date: sentAt))
            }
        }
        return PocketConversation(chat: chat, messages: messages, approval: nil, revision: String(stage))
    }
}

extension AppState {
    /// Runs against an isolated, provisioned runner through the real Pocket transport.
    func checkRunnerOnDevice() async {
        let name = "Pocket runner device verification"
        let receipt = URL.documentsDirectory.appendingPathComponent("PocketRunnerProof.json")
        do {
            var pending: PocketWorkflow?
            for _ in 0..<25 {
                await refresh()
                pending = snapshot?.workflows?.first(where: { $0.name == name && $0.status == .approval })
                if pending != nil { break }
                try await Task.sleep(for: .milliseconds(400))
            }
            guard let pending else { throw PocketError("The fixture workflow did not reach Pocket.") }
            let review = try await reviewWorkflow(pending)
            guard review.steps.contains(where: { $0.output == "Confirm the observed result." }) else {
                throw PocketError("The workflow's approval evidence is missing.")
            }
            let result = try await reviewWorkflow(review.workflow, decision: "approve")
            guard result.workflow.id == pending.id else { throw PocketError("Pocket approved a different run.") }
            let data = try JSONEncoder().encode(["status": "approved", "run": pending.id.uuidString])
            try data.write(to: receipt, options: .atomic)
        } catch {
            if let data = try? JSONEncoder().encode(["status": "failed", "message": error.localizedDescription]) {
                try? data.write(to: receipt, options: .atomic)
            }
        }
    }
}
#endif
