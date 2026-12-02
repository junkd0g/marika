import Foundation

public enum ModelWorkflow: String, CaseIterable, Sendable, Identifiable {
    case chat, agents, ticketCreation, ticketWork, qa, designImport, research, comparison
    case codeReview, completion, apiDiscovery, pipelineDiagnosis, artifacts, scheduledJobs

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chat: "Chat"
        case .agents: "Agent tasks"
        case .ticketCreation: "Ticket creation"
        case .ticketWork: "Ticket work"
        case .qa: "QA case drafting"
        case .designImport: "Design import"
        case .research: "Research"
        case .comparison: "Model comparisons"
        case .codeReview: "Code review"
        case .completion: "Code completion"
        case .apiDiscovery: "API discovery"
        case .pipelineDiagnosis: "Pipeline diagnosis"
        case .artifacts: "Plans and deliverables"
        case .scheduledJobs: "Scheduled jobs"
        }
    }
}

public struct ProviderModelPreferences: Codable, Equatable, Sendable {
    fileprivate var defaultModel: String?
    fileprivate var workflows: [String: String] = [:]
}

extension Preferences {
    public func modelOverride(for agent: AgentKind, workflow: ModelWorkflow? = nil) -> String? {
        guard let provider = modelPreferences?[agent.rawValue] else { return nil }
        if let workflow { return Self.modelID(provider.workflows[workflow.rawValue]) }
        return Self.modelID(provider.defaultModel)
    }

    public func resolvedModel(for agent: AgentKind, workflow: ModelWorkflow, explicit: String? = nil) -> String? {
        Self.modelID(explicit) ?? modelOverride(for: agent, workflow: workflow) ?? modelOverride(for: agent)
    }

    public mutating func setModel(_ id: String?, for agent: AgentKind, workflow: ModelWorkflow? = nil) {
        var providers = modelPreferences ?? [:]
        var provider = providers[agent.rawValue] ?? ProviderModelPreferences()
        if let workflow { provider.workflows[workflow.rawValue] = Self.modelID(id) }
        else { provider.defaultModel = Self.modelID(id) }
        providers[agent.rawValue] = provider.defaultModel == nil && provider.workflows.isEmpty ? nil : provider
        modelPreferences = providers.isEmpty ? nil : providers
    }

    private static func modelID(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value != "default" else { return nil }
        return value
    }
}

extension SessionMeta {
    public var modelWorkflow: ModelWorkflow {
        guard let task = agentTask else { return .chat }
        if let id = task.modelWorkflowID, let workflow = ModelWorkflow(rawValue: id) { return workflow }
        if task.ticketID != nil { return .ticketWork }
        if task.designImportID != nil { return .designImport }
        return .agents
    }
}

extension Workspace {
    public func modelWorkflow(for session: SessionMeta) -> ModelWorkflow {
        let workflow = session.modelWorkflow
        guard workflow == .agents, session.agentTask?.modelWorkflowID == nil,
              let project = projects.first(where: { $0.id == session.projectID }) else { return workflow }
        let id = session.id
        if project.apiAgentID == id { return .apiDiscovery }
        if project.statsAgentID == id { return .codeReview }
        if project.qa?.drafts.contains(where: { $0.sessionID == id }) == true { return .qa }
        if project.research?.contains(where: { $0.sessionID == id }) == true { return .research }
        if project.comparisons?.contains(where: { $0.claudeID == id || $0.codexID == id || $0.synthesisID == id }) == true {
            return .comparison
        }
        if project.tools?.schedules.contains(where: { $0.runs.contains(id) }) == true { return .scheduledJobs }
        return workflow
    }
}
