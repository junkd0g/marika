import Foundation
import MarikaCore

extension AppModel {
    func showHome(overview: Bool = false) {
        openSpaceSection(.projects)
        landingPage = overview && selectedProject != nil ? .overview : .home
    }

    func showTools() {
        paletteShowsTools = true
        showsCommandPalette = true
    }

    func rememberTool(_ tool: WorkspaceTool) {
        guard selectedSpace.recentTools?.first != tool.id else { return }
        changeCurrentSpace { $0.recordTool(tool) }
    }

    func changeCurrentSpace(_ update: (inout ProjectSpace) -> Void) {
        let spaceID = selectedSpace.id
        editSpaceContent { workspace in
            guard let index = workspace.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
            update(&workspace.spaces[index])
        }
    }

    func openTool(_ tool: WorkspaceTool) {
        if let panel = tool.panel {
            guard let project = selectedProject else { chooseProject(); return }
            if panel == .research { researchSections[project.id] = "Research" }
            switchPanel(panel)
        } else {
            switch tool.id {
            case "Tickets": openSpaceSection(.tickets)
            case "Notes": openSpaceSection(.notes)
            case "Knowledge":
                guard let project = selectedProject else { chooseProject(); return }
                showResearchSection("Knowledge", project: project)
            default: return
            }
        }
        rememberTool(tool)
    }

    func newDeliveryDefaults() -> TicketDeliveryDefaults {
        var defaults = TicketDeliveryDefaults()
        let provider = workspace.preferences.defaultAgent
        let modelID = workspace.preferences.resolvedModel(for: provider, workflow: .chat)
            ?? capabilities[provider]?.models.first(where: { $0.id != "default" })?.id ?? ""
        let agent = TicketDeliveryAgent(provider: provider, model: modelID)
        defaults.scoper = agent; defaults.implementer = agent
        defaults.reviewers = [agent]; defaults.testers = [agent]
        return defaults
    }

    func showTickets(for project: Project) {
        if selectedProject?.id != project.id { openProject(project) }
        openSpaceSection(.tickets)
        ticketFilterID = project.id
    }

    /// Starting from Home or a tool always creates a draft for review, never sends it.
    func prepareChat(_ text: String, in project: Project, intent: ChatIntent = .build) async -> Bool {
        guard let current = self.project(id: project.id), current.spaceID == selectedSpace.id else { return false }
        let session = newSession(in: current)
        await open(session.id)
        guard let controller = controllers[session.id], !controller.meta.hasDraft, !controller.hasStarted else { return false }
        controller.setChatIntent(intent)
        controller.draft = text
        if selectedSessionID == session.id {
            openAgentChat(session.id)
        }
        return true
    }
}
