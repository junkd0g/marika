import MarikaCore
import SwiftUI

struct TicketDeliverySettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectID: UUID
    let start: (() async throws -> Void)?
    @State var draft: TicketDeliveryDefaults
    @State private var saving = false
    @State private var error: String?

    private var validationMessage: String? {
        do { try draft.validate(); return nil } catch { return error.localizedDescription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                WorkspaceGlyph(name: "point.3.connected.trianglepath.dotted", size: 42)
                WorkspaceHeading(title: "Software Factory", subtitle: "Team for " + (model.project(id: projectID)?.name ?? "this project"))
            }
            Text("Review and QA findings go back to the author for fixes.").foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 10) {
                    HStack {
                        Text("Stage").frame(width: 120, alignment: .leading)
                        Text("Provider").frame(width: 126, alignment: .leading)
                        Text("Model")
                        Spacer()
                    }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Divider()
                    role("Scope", agent: $draft.scoper)
                    role("Implement", agent: $draft.implementer)
                    participants("Reviewer", agents: $draft.reviewers)
                    participants("QA agent", agents: $draft.testers)
                }.padding(.trailing, 8)
            }
            HStack(alignment: .bottom, spacing: 16) {
                WorkspaceFormField(title: "Project test command") {
                    TextField("e.g. swift test", text: $draft.checkCommand).textFieldStyle(.workspace)
                        .accessibilityIdentifier("delivery-check-command")
                        .help("Runs in the delivery worktree. Failed checks go back to the author.")
                }
                WorkspaceFormField(title: "Attempts") {
                    WorkspaceSelect(title: "Maximum attempts", selection: $draft.maximumRounds,
                        options: Array(1...5), label: { String($0) }, height: 36).frame(width: 86)
                }
            }
            HStack(spacing: 12) {
                Image(systemName: draft.bypassProviderPrompts ? "exclamationmark.triangle" : "lock")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Bypass prompts for Codex and Claude").fontWeight(.medium)
                    Text(draft.bypassProviderPrompts ? "Tools can act outside the worktree. Gemini uses its own permissions." : "Gemini uses its own permissions.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Bypass prompts", isOn: $draft.bypassProviderPrompts).labelsHidden().toggleStyle(.switch)
            }.padding(12).background(draft.bypassProviderPrompts ? Theme.attention.opacity(0.12) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(WorkspaceButtonStyle(kind: .quiet))
                Spacer()
                if let message = error ?? validationMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Button(start == nil ? "Save defaults" : "Save and run") { save() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary)).disabled(validationMessage != nil)
                    .keyboardShortcut(.defaultAction).background(SpaceContentMarker(name: "delivery-save-defaults"))
            }
        }.padding(24).frame(width: 610, height: 592).background(Theme.canvas)
            .disabled(saving).onChange(of: draft) { error = nil }
            .background(SpaceContentMarker(name: "delivery-defaults-sheet"))
    }

    private func role(_ title: String, agent: Binding<TicketDeliveryAgent>) -> some View {
        HStack(spacing: 8) {
            Text(title).fontWeight(.medium).frame(width: 120, alignment: .leading)
            WorkspaceSelect(title: title + " provider", selection: Binding(get: { agent.wrappedValue.provider }, set: { provider in
                if provider != agent.wrappedValue.provider { agent.wrappedValue = TicketDeliveryAgent(provider: provider) }
            }), options: AgentKind.availableProviders, label: { $0.shortName }, height: 36).frame(width: 126)
            FactoryModelPicker(title: title, agent: agent)
        }
    }

    private func participants(_ title: String, agents: Binding<[TicketDeliveryAgent]>) -> some View {
        ForEach(agents.wrappedValue.indices, id: \.self) { i in
            HStack(spacing: 6) {
                role("\(title) \(i + 1)", agent: agents[i])
                if agents.wrappedValue.count > 1 {
                    Button { agents.wrappedValue.remove(at: i) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).accessibilityLabel("Remove \(title) \(i + 1)")
                }
                if i == agents.wrappedValue.count - 1 && i < 2 {
                    Button { agents.wrappedValue.append(.init(provider: model.workspace.preferences.defaultAgent)) } label: {
                        Image(systemName: "plus.circle").frame(width: 22, height: 26)
                    }.buttonStyle(.plain).foregroundStyle(Theme.action).help("Add " + title).accessibilityLabel("Add " + title)
                }
            }
        }
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.saveTicketDeliveryDefaults(draft, projectID: projectID)
                try await start?()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct FactoryModelPicker: View {
    @Environment(AppModel.self) private var model
    let title: String
    @Binding var agent: TicketDeliveryAgent
    @State private var search = ""
    @State private var expanded = false
    private var models: [ModelOption] { model.capabilities[agent.provider]?.models.filter { $0.id != "default" } ?? [] }

    var body: some View {
        HStack(spacing: 5) {
            TextField("Choose model or enter ID", text: $agent.model).textFieldStyle(.plain)
                .accessibilityLabel(title + " model ID").help(agent.model)
            if !models.isEmpty {
                Button { search = ""; expanded.toggle() } label: { Image(systemName: "chevron.down").frame(width: 20, height: 24) }
                    .buttonStyle(.plain).accessibilityLabel(title + " available models")
                    .popover(isPresented: $expanded) {
                        VStack {
                            WorkspaceSearchField(placeholder: "Search available models", text: $search)
                            ScrollView {
                                ForEach(models.filter { search.isEmpty || ($0.name + " " + $0.id).localizedStandardContains(search) }) { option in
                                    Button { agent.model = option.id; expanded = false } label: {
                                        VStack(alignment: .leading) {
                                            Text(option.name)
                                            Text(option.id).font(.caption).foregroundStyle(.secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }.frame(width: 300, height: 260).padding()
                    }
            }
        }.workspaceControl(height: 36)
    }
}
