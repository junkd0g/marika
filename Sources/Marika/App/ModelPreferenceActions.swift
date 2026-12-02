import MarikaCore

extension SessionMeta {
    var workflowSettings: AgentSettings {
        AgentSettings(effort: effort, mode: mode, serviceTier: serviceTier)
    }
}

extension AppModel {
    func modelSettings(_ settings: AgentSettings, for agent: AgentKind, workflow: ModelWorkflow) -> AgentSettings {
        var resolved = settings
        resolved.model = workspace.preferences.resolvedModel(for: agent, workflow: workflow, explicit: settings.model)
        if resolved.model != settings.model,
           let option = capabilities[agent]?.models.first(where: { $0.id == resolved.model }) {
            if let effort = resolved.effort, !option.efforts.contains(effort) { resolved.effort = nil }
            if let tier = resolved.serviceTier, !option.speedOptions.contains(where: { $0.id == ServiceTierOption.requestValue(tier) }) {
                resolved.serviceTier = nil
            }
        }
        return resolved
    }

    func modelName(_ id: String, for agent: AgentKind) -> String {
        capabilities[agent]?.models.first(where: { $0.id == id })?.name ?? id
    }

    func defaultModelLabel(for agent: AgentKind, workflow: ModelWorkflow) -> String {
        guard let id = workspace.preferences.resolvedModel(for: agent, workflow: workflow) else { return "Provider default" }
        return "Default · " + modelName(id, for: agent)
    }
}
