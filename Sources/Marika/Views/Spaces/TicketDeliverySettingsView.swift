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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delivery agents").font(.title2.bold())
            Text("Choose the models Marika will use every time you run delivery in this project.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    agentRow("Problem and scope", agent: $draft.scoper)
                    agentRow("Implementation and fixes", agent: $draft.implementer)
                    participants("Code review", role: "Reviewer", add: "Add reviewer", agents: $draft.reviewers)
                    participants("Quality assurance", role: "QA agent", add: "Add QA agent", agents: $draft.testers)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Project test command").font(.headline)
                        TextField("For example, swift test", text: $draft.checkCommand)
                            .textFieldStyle(.workspace)
                            .accessibilityIdentifier("delivery-check-command")
                        Text("Runs in the delivery worktree. A failed check goes back to the implementation agent.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Stepper("Maximum attempts \(draft.maximumRounds)", value: $draft.maximumRounds, in: 1...5)
                }.padding(.vertical, 2)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Bypass prompts on Codex and Claude", isOn: $draft.bypassProviderPrompts)
                if draft.bypassProviderPrompts {
                    Text("This mode allows tools outside the worktree. Gemini follows its own provider permissions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.attention).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(start == nil ? "Save defaults" : "Save and run") { save() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .background(SpaceContentMarker(name: "delivery-save-defaults"))
            }
        }
        .padding(24)
        .frame(width: 580, height: 610)
        .disabled(saving)
        .background(SpaceContentMarker(name: "delivery-defaults-sheet"))
    }

    private func participants(_ title: String, role: String, add: String, agents: Binding<[TicketDeliveryAgent]>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(add, systemImage: "plus") {
                    agents.wrappedValue.append(.init(provider: model.workspace.preferences.defaultAgent))
                }.disabled(agents.wrappedValue.count >= 3)
            }
            ForEach(agents.wrappedValue.indices, id: \.self) { index in
                HStack(alignment: .bottom) {
                    agentRow("\(role) \(index + 1)", agent: agents[index])
                    if agents.wrappedValue.count > 1 {
                        Button(role: .destructive) { agents.wrappedValue.remove(at: index) } label: {
                            Image(systemName: "minus.circle")
                        }.accessibilityLabel("Remove \(role) \(index + 1)")
                    }
                }
            }
        }
    }

    private func agentRow(_ title: String, agent: Binding<TicketDeliveryAgent>) -> some View {
        let provider = agent.wrappedValue.provider
        let models = model.capabilities[provider]?.models.filter { $0.id != "default" } ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium))
            HStack {
                Picker("Provider", selection: agent.provider) {
                    ForEach(AgentKind.availableProviders) { Text($0.shortName).tag($0) }
                }.labelsHidden()
                    .accessibilityLabel(title + " provider")
                    .onChange(of: provider) { _, _ in agent.model.wrappedValue = "" }
                TextField("Model ID", text: agent.model)
                    .textFieldStyle(.workspace)
                    .accessibilityLabel(title + " model ID")
                if !models.isEmpty {
                    Menu("Models") {
                        ForEach(models) { model in
                            Button(model.name) { agent.model.wrappedValue = model.id }
                        }
                    }.accessibilityLabel(title + " available models")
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
