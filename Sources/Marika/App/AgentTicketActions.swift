import Foundation
import MarikaCore

extension AppModel {
    func launchTicketCreation(in spaceID: UUID, projectID: UUID, request: String) async throws -> UUID {
        guard let project = project(id: projectID), project.spaceID == spaceID else {
            throw TicketWorkError("Choose a project in this space.")
        }
        guard project.runtime == nil else { throw TicketWorkError("Choose a local project to create a ticket with AI.") }
        let requirement = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requirement.isEmpty else { throw TicketWorkError("Describe the ticket you want to create.") }
        let chat = workspace.chat(for: projectID)
        let agent = chat?.agent ?? workspace.preferences.defaultAgent
        var settings = chat?.workflowSettings ?? AgentSettings()
        settings.mode = .ask
        let prompt = """
            Create a ticket in Marika from my request below. Call project_create_ticket with a concise title and a Markdown description. \
            Use the context I provide and report the saved key. Do not edit the repository or start work on the ticket.

            \(requirement)
            """
        return try await launchAgent(in: project, agent: agent, settings: settings, prompt: prompt,
                                     isolated: false, name: "Create ticket", modelWorkflow: .ticketCreation).id
    }

    func createAgentTicket(_ args: JSONValue, callerID: UUID, projectID: UUID) async throws -> SpaceTicket {
        let draft = try AgentTicketDraft(arguments: args)
        guard let message = controllers[callerID]?.items.last(where: {
            if case .user = $0.content { return true }
            return false
        }) else { throw TicketWorkError("Ask for the ticket in the conversation first.") }
        let source = AgentTicketSource(sessionID: callerID, messageID: message.id, draft: draft)
        if let active = agentTicketWrites[source] { return try await active.value }
        if let saved = workspace.existingTicket(from: source) { return saved }

        let write = Task {
            let ticket = try editSpaceContent { try $0.createTicket(from: draft, projectID: projectID, source: source) }
            guard await save() else {
                editSpaceContent { workspace in
                    if let index = workspace.spaces.firstIndex(where: { $0.tickets.contains { $0.id == ticket.id } }) {
                        workspace.spaces[index].tickets.removeAll { $0.id == ticket.id }
                    }
                }
                throw TicketWorkError("Marika couldn't save the ticket. Try again after resolving the storage error.")
            }
            return ticket
        }
        agentTicketWrites[source] = write
        defer { agentTicketWrites[source] = nil }
        return try await write.value
    }
}
