import Foundation
import Testing
@testable import MarikaCore

struct ModelPreferencesTests {
    @Test func defaultsAndWorkflowOverridesAreIndependentByProvider() throws {
        var preferences = try JSONDecoder().decode(Preferences.self, from: Data(
            #"{"defaultAgent":"codex","defaultMode":"ask","claudeBilling":"subscription"}"#.utf8
        ))
        #expect(preferences.resolvedModel(for: .codex, workflow: .chat) == nil)

        preferences.setModel(" general ", for: .codex)
        preferences.setModel("qa-model", for: .codex, workflow: .qa)
        preferences.setModel("other-provider", for: .claude)
        preferences = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
        #expect(preferences.resolvedModel(for: .codex, workflow: .qa, explicit: "one-run") == "one-run")
        #expect(preferences.resolvedModel(for: .codex, workflow: .qa) == "qa-model")
        #expect(preferences.resolvedModel(for: .codex, workflow: .ticketWork) == "general")
        #expect(preferences.resolvedModel(for: .claude, workflow: .qa) == "other-provider")

        preferences.setModel(" ", for: .codex, workflow: .qa)
        #expect(preferences.resolvedModel(for: .codex, workflow: .qa) == "general")
        preferences.setModel(nil, for: .codex)
        #expect(preferences.resolvedModel(for: .codex, workflow: .qa) == nil)
    }

    @Test func oldTasksKeepTheirWorkflowAndNormalChatsStayChat() throws {
        var project = Project(path: "/fixture")
        let comparison = try ModelComparison(question: "Compare two designs")
        project.comparisons = [comparison]
        let worker = SessionMeta(id: comparison.codexID, projectID: project.id, agent: .codex, agentTask: AgentTask(prompt: "Compare"))
        var ticket = SessionMeta(projectID: project.id, agent: .codex, agentTask: AgentTask(prompt: "Fix"))
        ticket.agentTask?.ticketID = UUID()
        let chat = SessionMeta(id: comparison.claudeID, projectID: project.id, agent: .claude)
        let workspace = Workspace(projects: [project], sessions: [worker, ticket, chat])
        #expect(workspace.modelWorkflow(for: worker) == .comparison)
        #expect(workspace.modelWorkflow(for: ticket) == .ticketWork)
        #expect(workspace.modelWorkflow(for: chat) == .chat)
    }

    @MainActor @Test func existingAgentUsesChangedDefaultsOnTheNextTurnWithoutPinningThem() async throws {
        let probe = ModelSettingsProbe()
        var preferences = Preferences()
        preferences.setModel("initial", for: .codex)
        let session = SessionController(meta: SessionMeta(projectID: UUID(), agent: .codex)) { meta in
            await probe.update(settings: meta.settings)
            return probe
        }
        session.resolveSettings = { meta in
            var settings = meta.settings
            settings.model = preferences.resolvedModel(for: meta.agent, workflow: meta.modelWorkflow, explicit: settings.model)
            return settings
        }

        try await sendAndWait(session)
        #expect(session.meta.model == nil)
        preferences.setModel("chat-default", for: .codex, workflow: .chat)
        try await sendAndWait(session)
        #expect(session.meta.model == nil)

        session.update(settings: AgentSettings(model: "explicit"))
        preferences.setModel("new-chat-default", for: .codex, workflow: .chat)
        try await sendAndWait(session)
        session.update(settings: AgentSettings())
        try await sendAndWait(session)
        #expect(await probe.sentModels == ["initial", "chat-default", "explicit", "new-chat-default"])
        #expect(session.meta.model == nil)
        await session.shutdown()
    }

    @MainActor private func sendAndWait(_ session: SessionController) async throws {
        session.send(UserInput(text: "Hello"))
        let deadline = ContinuousClock.now + .seconds(3)
        while session.isBusy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!session.isBusy)
    }
}

private actor ModelSettingsProbe: AgentSession {
    nonisolated let events: AsyncStream<AgentEvent>
    private let sink: AsyncStream<AgentEvent>.Continuation
    private var settings = AgentSettings()
    private(set) var sentModels: [String?] = []

    init() { (events, sink) = AsyncStream.makeStream(of: AgentEvent.self) }
    func send(_ input: UserInput) async throws {
        sentModels.append(settings.model)
        sink.yield(.phaseChanged(.idle))
    }
    func interrupt() async {}
    func hasActiveTurn() async -> Bool { false }
    func answer(requestID: String, decision: ApprovalDecision) async {}
    func update(settings: AgentSettings) async { self.settings = settings }
    func shutdown() async { sink.finish() }
}
