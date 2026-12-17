import MarikaCore
import SwiftUI

struct ModelSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var agent: AgentKind = .codex
    @State private var refreshing = false

    private var options: [ModelOption] { model.capabilities[agent]?.models.filter { $0.id != "default" } ?? [] }

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $agent) {
                    ForEach(AgentKind.availableProviders) { Text($0.shortName).tag($0) }
                }.pickerStyle(.segmented)
                if options.isEmpty {
                    HStack {
                        Text("No models reported by \(agent.shortName).").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(refreshing ? "Refreshing…" : "Refresh Models") {
                            refreshing = true
                            Task {
                                defer { refreshing = false }
                                await model.refreshAgents(force: true)
                            }
                        }.disabled(refreshing)
                    }
                }
                picker("Default Model")
                    .background(SpaceContentMarker(name: "model-settings-default"))
            }
            Section {
                ForEach(ModelWorkflow.allCases.filter { $0 != .comparison || AgentKind.availableProviders.contains(.claude) }) { workflow in
                    picker(workflow.title, workflow: workflow)
                        .background(SpaceContentMarker(name: "model-settings-" + workflow.rawValue))
                }
            } header: {
                Text("Workflow Overrides")
            } footer: {
                Text("Choose a model for a workflow or use the default above. A model chosen for an individual chat or run takes precedence.")
            }
        }
        .formStyle(.grouped)
        .frame(height: 480)
        .onAppear {
            let preferred = model.workspace.preferences.defaultAgent
            agent = AgentKind.availableProviders.contains(preferred) ? preferred : .codex
        }
        .task { await model.refreshAgents() }
        .background(SpaceContentMarker(name: "model-settings"))
    }

    private func picker(_ title: String, workflow: ModelWorkflow? = nil) -> some View {
        let selected = model.workspace.preferences.modelOverride(for: agent, workflow: workflow)
        return Picker(title, selection: Binding(get: {
            model.workspace.preferences.modelOverride(for: agent, workflow: workflow) ?? ""
        }, set: { value in
            model.setPreferences { $0.setModel(value, for: agent, workflow: workflow) }
        })) {
            Text(workflow == nil ? "Provider default" : "Use Default Model").tag("")
            ForEach(options) { Text($0.name).tag($0.id) }
            if let selected, !options.contains(where: { $0.id == selected }) { Text(selected).tag(selected) }
        }
    }
}
