import Foundation
import Testing
@testable import MarikaCore

struct AgentTicketTests {
    @Test func aTicketUsesTheCallingProjectsSpaceAndKeepsItsSource() throws {
        let work = ProjectSpace(name: "Studio")
        var project = Project(path: "/studio")
        project.spaceID = work.id
        let draft = try AgentTicketDraft(arguments: ["title": " Fix login ", "body": "## Expected\nThe user stays signed in.",
                                                    "kind": "bug", "priority": "High"])
        let source = AgentTicketSource(sessionID: UUID(), messageID: "ticket-request", draft: draft)
        var workspace = Workspace(projects: [project], spaces: [.personal, work], selectedSpaceID: ProjectSpace.personalID)
        let ticket = try workspace.createTicket(from: draft, projectID: project.id, source: source)
        #expect(ticket.title == "Fix login")
        #expect(ticket.body == "## Expected\nThe user stays signed in.")
        #expect(ticket.status == .todo)
        #expect(ticket.kind == .bug)
        #expect(ticket.priority == .high)
        #expect(ticket.key == "STUDIO-1")
        #expect(ticket.projectID == project.id)
        #expect(workspace.selectedSpace.tickets.isEmpty)
        workspace.updateTicket(ticket.id, in: work.id) { $0.status = .inProgress }
        let restored = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
        #expect(restored.existingTicket(from: source)?.id == ticket.id)
        let followUp = AgentTicketSource(sessionID: source.sessionID, messageID: "another-request", draft: draft)
        #expect(restored.existingTicket(from: followUp) == nil)
    }

    @Test func malformedDraftsFailAndDefaultsAreDisclosed() throws {
        #expect(throws: TicketWorkError.self) { try AgentTicketDraft(arguments: ["title": " "]) }
        #expect(throws: TicketWorkError.self) { try AgentTicketDraft(arguments: ["title": "Fix login", "priority": "unknown"]) }
        #expect(throws: TicketWorkError.self) { try AgentTicketDraft(arguments: ["title": "Fix login", "body": true]) }
        let draft = try AgentTicketDraft(arguments: ["title": "Fix login"])
        #expect(draft.kind == .task)
        #expect(draft.priority == .medium)
        #expect(draft.body.isEmpty)
        let tool = try #require(AgentTaskTools.definitions.first { $0["name"]?.string == "project_create_ticket" })
        #expect(tool["annotations"]?["readOnlyHint"]?.bool == false)
        #expect(tool["annotations"]?["openWorldHint"]?.bool == false)
        #expect(AgentTaskTools.instructions.contains("call project_create_ticket"))
    }
}
