import MarikaCore
import SwiftUI

struct ProjectWorkflowsView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var editing: AutomationWorkflow?
    @State private var inputs: [UUID: String] = [:]
    @State private var expanded: UUID?
    @State private var error: String?
    @State private var webhookPort = 8742
    @State private var boardDrafts: [UUID: String] = [:]
    private var definitions: [AutomationWorkflow] { model.project(id: project.id)?.workflows ?? [] }
    private var runs: [WorkflowRun] { (model.project(id: project.id)?.workflowRuns ?? []).reversed() }
    private var tickets: [SpaceTicket] {
        model.workspace.spaces.flatMap(\.tickets).filter { $0.projectID == project.id && !$0.archived }
    }

    private var ticketPicker: some View {
        Picker("Ticket", selection: Bindable(model).workflowTicketSelection) {
            Text("No linked ticket").tag(nil as UUID?)
            ForEach(tickets) { ticket in
                Text(ticket.key + " · " + ticket.displayTitle).tag(Optional(ticket.id))
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Workflows").font(.title2.bold())
                        Text("Verify goals and coordinate agents in isolated worktrees.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu("Templates") {
                        Button("New goal") { editing = .verifiedGoal }
                        Button("New agent team") { editing = .agentTeam }
                        Divider()
                        ForEach(WorkflowPack.allCases) { pack in
                            Button(pack.rawValue) { editing = pack.makeWorkflow() }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                    Button("New workflow", systemImage: "plus") { editing = .triage }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        #if DEBUG
                        .background(DebugViewMarker(name: "workflow-new"))
                        #endif
                }
                if let error { Text(error).foregroundStyle(Theme.attention).textSelection(.enabled) }
                if definitions.isEmpty {
                    ContentUnavailableView {
                        Label("Set up your first team", systemImage: "person.3")
                    } description: {
                        Text("Customise a sample workflow before running it. For automatic review and QA, open a ticket and choose Software Factory.")
                    } actions: {
                        Button("Use the agent team template") { editing = .agentTeam }
                        Button("Open tickets") { model.showTickets(for: project) }
                    }
                }
                ForEach(definitions) { definition in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(definition.name).font(.headline)
                            Spacer()
                            Button("Edit") { editing = definition }.buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                            Button(expanded == definition.id ? "Close" : "Configure", systemImage: expanded == definition.id ? "chevron.up" : "chevron.down") {
                                expanded = expanded == definition.id ? nil : definition.id
                            }.buttonStyle(WorkspaceButtonStyle(compact: true))
                        }
                        let separator = definition.steps.contains { $0.dependencies != nil } ? " · " : " → "
                        Text(definition.steps.map(\.name).joined(separator: separator)).foregroundStyle(.secondary)
                        if let goal = definition.goal { Text(goal.objective).font(.callout).foregroundStyle(.secondary) }
                        if expanded == definition.id {
                            Divider()
                            if !tickets.isEmpty {
                                ticketPicker
                            }
                            TextField("Run input (optional)", text: Binding(get: { inputs[definition.id] ?? "" }, set: { inputs[definition.id] = $0 })).textFieldStyle(.workspace)
                            HStack {
                                Spacer()
                                Button("Run workflow", systemImage: "play.fill") {
                                    let input = inputs[definition.id] ?? ""
                                    let ticket = tickets.first { $0.id == model.workflowTicketSelection }?.id
                                    perform { _ = try await model.startWorkflow(definition.id, projectID: project.id, input: input, ticketID: ticket) }
                                }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                                    .disabled(runs.contains { $0.workflowID == definition.id && $0.active })
                            }
                        }
                        if definition.scheduleEnabled { Text("Schedule: \(definition.cron ?? "") · \(definition.timeZoneID)").font(.caption) }
                        if definition.webhookEnabled {
                            HStack {
                                Text(model.workflowEndpoint ?? "Webhook unavailable").font(.caption.monospaced())
                                Button("Copy webhook request") { model.copyWorkflowWebhook(projectID: project.id, workflowID: definition.id) }.disabled(model.workflowEndpoint == nil)
                            }
                        }
                    }.workspaceCard(padding: 16)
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
                        if run.active { WorkTiming(start: run.createdAt, last: run.updatedAt) }
                        if let failure = run.error { Text(failure).foregroundStyle(Theme.attention).textSelection(.enabled) }
                        if let ticketID = run.ticketID, let ticket = tickets.first(where: { $0.id == ticketID }) {
                            Button("Open \(ticket.key)") { model.openTicket(ticketID) }.buttonStyle(.link)
                        }
                        if let goal = run.goal {
                            Text(goal.objective).font(.callout).textSelection(.enabled)
                            Text("Attempt \(run.goalAttempt ?? 1) · Automatic attempts \(goal.attempts)")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(run.goalEvidence ?? []) { evidence in
                                DisclosureGroup {
                                    Text(evidence.command).font(.caption.monospaced()).textSelection(.enabled)
                                    Text(evidence.output).font(.caption).textSelection(.enabled)
                                } label: {
                                    Label("\(evidence.stepName) · Attempt \(evidence.attempt) · \(evidence.timedOut ? "Timed out" : "Exit \(evidence.status)")",
                                          systemImage: evidence.passed ? "checkmark.circle" : "xmark.circle")
                                }
                            }
                        }
                        if run.active || run.board?.isEmpty == false {
                            DisclosureGroup("Team board") {
                                ForEach(run.board ?? []) { update in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(update.author).font(.caption.weight(.semibold))
                                        Text(update.text).font(.caption).textSelection(.enabled)
                                    }.padding(.vertical, 4)
                                }
                                if run.active {
                                    HStack {
                                        TextField("Post an update", text: Binding(
                                            get: { boardDrafts[run.id] ?? "" }, set: { boardDrafts[run.id] = $0 }))
                                        Button("Post") {
                                            let text = boardDrafts[run.id] ?? ""
                                            perform {
                                                try await model.postWorkflowUpdate(run.id, projectID: project.id, author: "You", text: text)
                                                if boardDrafts[run.id] == text { boardDrafts[run.id] = nil }
                                            }
                                        }.disabled(boardDrafts[run.id]?.isEmpty != false)
                                    }
                                }
                            }
                        }
                        ForEach(Array(run.steps.enumerated()), id: \.element.step.id) { index, stage in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(index + 1). \(stage.step.name)").fontWeight(.medium)
                                    Text(stage.statusLabel).foregroundStyle(.secondary)
                                    Spacer()
                                    if let sessionID = stage.sessionID {
                                        Button("Open agent") { model.openAgentChat(sessionID) }
                                        if stage.workspace != nil, stage.status.resolved {
                                            Button("Review changes") { model.reviewAgentID = sessionID }
                                        }
                                    }
                                }
                                if let workspace = stage.workspace {
                                    Text(workspace.branch).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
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
                Button("Export runner profile…") {
                    do { try WorkflowRunner.export(model.project(id: project.id) ?? project) }
                    catch { self.error = error.localizedDescription }
                }.disabled(definitions.isEmpty || project.runtime != nil)
                Text("Local schedules run while Marika or the workflow runner is open. The runner uses a separate state directory. Webhooks listen on this Mac’s loopback interface.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }.background(Theme.canvas)
            .onAppear {
                webhookPort = model.workspace.preferences.workflowWebhookPort ?? 8742
                if !tickets.contains(where: { $0.id == model.workflowTicketSelection }) { model.workflowTicketSelection = nil }
            }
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
            Text(definition.goal == nil ? "Workflow" : "Verified goal").font(.title2.bold())
            TextField("Name", text: $definition.name).textFieldStyle(.workspace)
            if let goal = Binding<WorkflowGoal>($definition.goal) {
                TextField("Objective and completion criteria", text: goal.objective, axis: .vertical).textFieldStyle(.workspace)
                Stepper("Automatic attempts \(goal.attempts.wrappedValue)", value: goal.attempts, in: 1...5)
            }
            ScrollView {
                VStack(spacing: 14) {
                    ForEach($definition.steps) { $step in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                TextField("Step name", text: $step.name)
                                Button { move(step.id, offset: -1) } label: { Image(systemName: "arrow.up") }.help("Move step up")
                                Button { move(step.id, offset: 1) } label: { Image(systemName: "arrow.down") }.help("Move step down")
                                WorkspaceChoicePicker(title: "Type", selection: $step.kind, options: WorkflowStep.Kind.allCases, label: \.rawValue).frame(width: 180)
                                Button { remove(step.id) } label: { Image(systemName: "trash") }
                            }
                            Text(step.kind == .command ? "Shell command" : "Instructions").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: $step.instruction).font(.system(size: 12)).frame(minHeight: 64).border(.secondary.opacity(0.2))
                            if step.kind == .agent {
                                HStack {
                                    WorkspaceChoicePicker(title: "Agent", selection: $step.agent, options: AgentKind.availableProviders, label: \.shortName)
                                    WorkspaceChoicePicker(title: "Permissions", selection: $step.mode, options: [.ask, .plan, .auto]) { mode in mode == .plan ? "Read only" : mode == .auto ? "Auto" : "Ask first" }
                                }
                                TextField("Model (provider default when empty)", text: Binding(get: { step.model ?? "" }, set: { step.model = $0.isEmpty ? nil : $0 })).textFieldStyle(.workspace)
                            }
                            if definition.goal != nil, step.kind == .command {
                                Toggle("Use exit status as goal evidence", isOn: Binding(
                                    get: { step.verifiesGoal == true }, set: { step.verifiesGoal = $0 }))
                            } else if definition.goal == nil {
                                if step.kind == .agent || step.kind == .command {
                                    Toggle("Run in its own worktree", isOn: Binding(
                                        get: { step.usesOwnWorktree == true }, set: { step.usesOwnWorktree = $0 }))
                                }
                                dependencies(for: $step)
                                if step.kind == .command && step.usesOwnWorktree != true {
                                    Toggle("Record a source check", isOn: Binding(
                                        get: { step.recordsSourceCheck == true }, set: { step.recordsSourceCheck = $0 }))
                                }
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

    private func remove(_ id: UUID) {
        definition.steps.removeAll { $0.id == id }
        for index in definition.steps.indices {
            definition.steps[index].dependencies?.removeAll { $0.stepID == id }
        }
    }

    private func dependencies(for step: Binding<WorkflowStep>) -> some View {
        let earlier = definition.steps.prefix { $0.id != step.wrappedValue.id }
        return DisclosureGroup("Dependencies") {
            Button("Use previous step by default") { step.wrappedValue.dependencies = nil }
            Button("Start independently") { step.wrappedValue.dependencies = [] }
            ForEach(Array(earlier)) { source in
                Picker(source.name, selection: Binding<WorkflowDependency.Outcome?>(
                    get: { step.wrappedValue.dependencies?.first { $0.stepID == source.id }?.outcome },
                    set: { outcome in
                        var values = step.wrappedValue.dependencies ?? []
                        values.removeAll { $0.stepID == source.id }
                        if let outcome { values.append(WorkflowDependency(source.id, outcome: outcome)) }
                        step.wrappedValue.dependencies = values
                    })) {
                    Text("No dependency").tag(nil as WorkflowDependency.Outcome?)
                    ForEach(WorkflowDependency.Outcome.allCases, id: \.self) { outcome in
                        Text(outcome.rawValue.capitalized).tag(Optional(outcome))
                    }
                }
            }
        }
    }
}
