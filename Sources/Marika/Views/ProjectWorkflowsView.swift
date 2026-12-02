import MarikaCore
import SwiftUI

struct ProjectWorkflowsView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var editing: AutomationWorkflow?
    @State private var input = ""
    @State private var error: String?
    @State private var webhookPort = 8742
    private var definitions: [AutomationWorkflow] { model.project(id: project.id)?.workflows ?? [] }
    private var runs: [WorkflowRun] { (model.project(id: project.id)?.workflowRuns ?? []).reversed() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Workflows").font(.title2.bold())
                        Text("Run agent, command and approval steps in an isolated worktree.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("New workflow") { editing = .triage }
                        #if DEBUG
                        .background(DebugViewMarker(name: "workflow-new"))
                        #endif
                }
                if let error { Text(error).foregroundStyle(Theme.attention).textSelection(.enabled) }
                TextField("Input for the next run (optional)", text: $input).textFieldStyle(.workspace)
                if definitions.isEmpty {
                    ContentUnavailableView("Build a workflow", systemImage: "arrow.triangle.branch", description: Text("Start with triage, fix and review, or create your own sequence. Completed steps are saved so you can continue after a restart."))
                }
                ForEach(definitions) { definition in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(definition.name).font(.headline)
                            Spacer()
                            Button("Edit") { editing = definition }
                            Button("Run") { perform { _ = try await model.startWorkflow(definition.id, projectID: project.id, input: input) } }
                                .disabled(runs.contains { $0.workflowID == definition.id && $0.active })
                        }
                        Text(definition.steps.map(\.name).joined(separator: " → ")).foregroundStyle(.secondary)
                        if definition.scheduleEnabled { Text("Schedule: \(definition.cron ?? "") · \(definition.timeZoneID)").font(.caption) }
                        if definition.webhookEnabled {
                            HStack {
                                Text(model.workflowEndpoint ?? "Webhook unavailable").font(.caption.monospaced())
                                Button("Copy webhook request") { model.copyWorkflowWebhook(projectID: project.id, workflowID: definition.id) }.disabled(model.workflowEndpoint == nil)
                            }
                        }
                    }.padding(16).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                if let error = model.workflowServerError { Text("Webhook: " + error).font(.caption).foregroundStyle(Theme.attention) }
                if definitions.contains(where: \.webhookEnabled) {
                    HStack {
                        Text("Local webhook port")
                        TextField("Port", value: $webhookPort, format: .number.grouping(.never)).frame(width: 90)
                        Button("Apply port") {
                            guard (1025...65535).contains(webhookPort) else { error = "Choose a port from 1025 to 65535."; return }
                            model.setPreferences { $0.workflowWebhookPort = webhookPort }
                            Task { await model.configureWorkflowWebhooks() }
                        }
                    }
                }
                if !runs.isEmpty { Text("Run history").font(.headline) }
                ForEach(runs) { run in
                    DisclosureGroup {
                        if let failure = run.error { Text(failure).foregroundStyle(Theme.attention).textSelection(.enabled) }
                        ForEach(Array(run.steps.enumerated()), id: \.element.step.id) { index, stage in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(index + 1). \(stage.step.name)").fontWeight(.medium)
                                    Text(stage.status.rawValue.capitalized).foregroundStyle(.secondary)
                                    Spacer()
                                    if let sessionID = stage.sessionID { Button("Open agent") { model.openAgentChat(sessionID) } }
                                }
                                if stage.status == .approval { Text(stage.step.instruction) }
                                if !stage.output.isEmpty {
                                    DisclosureGroup("Output") { ScrollView { Text(stage.output).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 200) }
                                }
                            }.padding(.vertical, 7)
                        }
                        HStack {
                            if run.status == .approval { Button("Approve and continue") { perform { try await model.resumeWorkflow(run.id, projectID: project.id, approve: true) } } }
                            if [.failed, .interrupted].contains(run.status) { Button("Retry unfinished step") { perform { try await model.resumeWorkflow(run.id, projectID: project.id, approve: false) } } }
                            if run.active { Button("Cancel run", role: .destructive) { model.cancelWorkflow(run.id, projectID: project.id) } }
                            if let sessionID = run.steps.reversed().compactMap(\.sessionID).first {
                                Button("Review changes") { model.reviewAgentID = sessionID }
                            }
                        }
                    } label: {
                        HStack { Text(run.name); Spacer(); Text(run.status.rawValue.capitalized).foregroundStyle(.secondary); Text(run.createdAt, style: .date).font(.caption) }
                    }.padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                Text("Schedules and webhooks run while Marika is open. Webhooks listen on this Mac's loopback interface and require the token included in Copy webhook request. Keep that request private.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }.background(Theme.canvas)
            .onAppear { webhookPort = model.workspace.preferences.workflowWebhookPort ?? 8742 }
            .sheet(item: $editing) { definition in
                WorkflowEditor(definition: definition) { updated in try await model.saveWorkflow(updated, projectID: project.id) }
            }
            #if DEBUG
            .background(DebugViewMarker(name: "workflows-workspace"))
            #endif
    }
    private func perform(_ operation: @escaping () async throws -> Void) {
        Task { do { try await operation(); error = nil } catch { self.error = error.localizedDescription } }
    }
}

private struct WorkflowEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var definition: AutomationWorkflow
    let save: (AutomationWorkflow) async throws -> Void
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Workflow").font(.title2.bold())
            TextField("Name", text: $definition.name).textFieldStyle(.workspace)
            ScrollView {
                VStack(spacing: 14) {
                    ForEach($definition.steps) { $step in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                TextField("Step name", text: $step.name)
                                Button { move(step.id, offset: -1) } label: { Image(systemName: "arrow.up") }.help("Move step up")
                                Button { move(step.id, offset: 1) } label: { Image(systemName: "arrow.down") }.help("Move step down")
                                WorkspaceChoicePicker(title: "Type", selection: $step.kind, options: WorkflowStep.Kind.allCases, label: \.rawValue).frame(width: 180)
                                Button { definition.steps.removeAll { $0.id == step.id } } label: { Image(systemName: "trash") }
                            }
                            TextEditor(text: $step.instruction).font(.system(size: 12)).frame(minHeight: 64).border(.secondary.opacity(0.2))
                            if step.kind == .agent {
                                HStack {
                                    WorkspaceChoicePicker(title: "Agent", selection: $step.agent, options: AgentKind.availableProviders, label: \.shortName)
                                    WorkspaceChoicePicker(title: "Permissions", selection: $step.mode, options: [.ask, .plan, .auto]) { mode in mode == .plan ? "Read only" : mode == .auto ? "Auto" : "Ask first" }
                                }
                                TextField("Model (provider default when empty)", text: Binding(get: { step.model ?? "" }, set: { step.model = $0.isEmpty ? nil : $0 })).textFieldStyle(.workspace)
                            }
                            if step.kind != .approval { Stepper("Timeout: \(step.timeoutSeconds) seconds", value: $step.timeoutSeconds, in: 30...7200, step: 30) }
                        }.padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                    }
                    Button("Add step") { definition.steps.append(WorkflowStep(name: "New step", kind: .agent, instruction: "")) }
                    Toggle("Run on a schedule", isOn: $definition.scheduleEnabled)
                    if definition.scheduleEnabled {
                        HStack {
                            TextField("Cron, e.g. 0 9 * * MON-FRI", text: Binding(get: { definition.cron ?? "" }, set: { definition.cron = $0 }))
                            TextField("Time zone", text: $definition.timeZoneID)
                        }.textFieldStyle(.workspace)
                    }
                    Toggle("Allow authenticated local webhooks", isOn: $definition.webhookEnabled)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.attention) }
            HStack { Button("Cancel") { dismiss() }; Spacer(); Button("Save") {
                saving = true
                Task { do { try await save(definition); dismiss() } catch { self.error = error.localizedDescription; saving = false } }
            }.disabled(saving) }
        }.padding(22).frame(width: 660, height: 650).background(Theme.canvas)
    }
    private func move(_ id: UUID, offset: Int) {
        guard let index = definition.steps.firstIndex(where: { $0.id == id }), definition.steps.indices.contains(index + offset) else { return }
        definition.steps.swapAt(index, index + offset)
    }
}
