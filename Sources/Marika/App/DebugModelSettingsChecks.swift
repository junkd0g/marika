#if DEBUG
import MarikaCore

extension DebugDriver {
    static func checkModelSettings(_ model: AppModel) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil, let project = model.selectedProject else {
            throw DriverError("Use an isolated model settings fixture")
        }
        let chat = try await current(model)
        let provider = chat.meta.agent
        chat.onCapabilities?(provider, AgentCapabilities(models: [
            ModelOption(id: "fixture-general", name: "General Model"),
            ModelOption(id: "fixture-qa", name: "QA Model")
        ]))
        model.setPreferences {
            $0.defaultAgent = provider
            $0.setModel("fixture-general", for: provider)
            $0.setModel("fixture-qa", for: provider, workflow: .qa)
        }
        let chatID = chat.id
        model.agentFactoryOverride = { meta in
            let expected = meta.id == chatID ? "fixture-general" : "fixture-qa"
            guard meta.model == expected else { throw DriverError("The provider received the wrong model for \(meta.modelWorkflow.title)") }
            return DebugTaskAgent(seconds: 0.05)
        }
        chat.send(UserInput(text: "Check the default for this project chat."))
        try await waitFor("idle", model, timeout: 6, approving: false)
        guard TaskCompletionSummary(items: chat.items)?.outcome == .completed, chat.meta.model == nil else {
            throw DriverError("Chat did not use its inherited model")
        }

        try await model.draftQACases(project: project, requirement: "Test login", ticketID: nil, designIDs: [], agent: provider)
        guard let draft = model.qa(for: project).data.drafts.last, let worker = model.controllers[draft.sessionID] else {
            throw DriverError("QA worker did not launch")
        }
        for _ in 0..<120 where worker.isBusy { try await pause(0.05) }
        guard TaskCompletionSummary(items: worker.items)?.outcome == .completed,
              worker.meta.model == nil, worker.meta.modelWorkflow == .qa else {
            throw DriverError("QA did not use its workflow override")
        }
    }
}
#endif
