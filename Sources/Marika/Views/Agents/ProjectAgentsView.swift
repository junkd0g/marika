import MarikaCore
import SwiftUI

struct ProjectAgentsView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var brief = ""
    @State private var configureTask = false
    @State private var filter: AgentTaskFilter = .all
    @State private var renameTarget: UUID?
    @State private var renameText = ""

    private func presentation(_ task: SessionMeta) -> AgentTaskPresentation {
        let controller = model.controllers[task.id]
        return AgentTaskPresentation(meta: controller?.meta ?? task, items: controller?.items ?? [],
                                     phase: controller?.phase ?? .idle, approval: controller?.pendingApproval, activity: controller?.activity)
    }
    private var activeCount: Int { tasks.filter { presentation($0).state.isActive }.count }
    private var attentionCount: Int { tasks.filter { presentation($0).state.needsAttention }.count }
    private var visibleTasks: [SessionMeta] {
        tasks.filter { filter.includes(presentation($0).state) }
    }

    private var tasks: [SessionMeta] {
        model.sessions(in: project).filter { $0.agentTask != nil || model.controllers[$0.id]?.isBusy == true }
    }

    var body: some View {
        if let selected = model.selectedAgentTaskIDs[project.id], tasks.contains(where: { $0.id == selected }) {
            AgentTaskDetailView(project: project, sessionID: selected)
        } else { taskList }
    }

    private var taskList: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                heading
                if !tasks.isEmpty { filters }
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            if tasks.isEmpty {
                VStack(spacing: 16) {
                    WorkspaceGlyph(name: "person.2", size: 52)
                    Text("What should the agent do?").font(.title2.bold())
                    Text("Review permissions and isolation before launching.").foregroundStyle(.secondary)
                    VStack(spacing: 14) {
                        TextField("Describe a task…", text: $brief, axis: .vertical).textFieldStyle(.plain).lineLimit(2...6)
                        HStack {
                            Label(project.name, systemImage: "folder").foregroundStyle(.secondary)
                            Spacer()
                            Button("Set up task", systemImage: "arrow.right") { configureTask = true }
                                .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        }
                    }.workspaceCard().frame(maxWidth: 550)
                }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .sheet(isPresented: $configureTask) {
                        LaunchAgentView(project: project, initialPrompt: brief, onLaunched: { _ in brief = "" })
                    }
            } else if visibleTasks.isEmpty {
                ContentUnavailableView(filter == .needsAttention ? "No agents need attention" : "No \(filter.rawValue.lowercased()) agents", systemImage: "person.2",
                    description: Text("Choose All to see every agent in this project.")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleTasks) { meta in
                            AgentTaskCard(meta: meta, controller: model.controllers[meta.id]) {
                                renameText = model.controllers[meta.id]?.meta.title ?? meta.title; renameTarget = meta.id
                            }
                            if meta.id != visibleTasks.last?.id { Divider().padding(.leading, 60) }
                        }
                    }
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline) }
                    .padding(.horizontal, 24).padding(.bottom, 24)
                }
            }
            Divider()
            HStack(spacing: 7) {
                Image(systemName: "folder")
                Text(tasks.contains(where: { $0.agentTask?.workspace != nil }) ? "Review isolated changes before applying" : "Agents use this project's files")
                Spacer()
                Text(project.name).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
        .task(id: tasks.map(\.id)) {
            for task in tasks { await model.open(task.id) }
        }
        .alert("Rename agent", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Agent name", text: $renameText)
            Button("Save") { if let id = renameTarget { model.rename(id, to: renameText) }; renameTarget = nil }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        } message: { Text("The agent's @mention stays the same.") }
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Agents").font(.system(size: 20, weight: .semibold))
            HStack {
                Button("Queue (\((model.project(id: project.id)?.taskQueue?.pendingCount ?? 0) + (model.project(id: project.id)?.taskQueue?.items.count { $0.state == .failed } ?? 0)))", systemImage: "list.bullet.clipboard") { model.taskQueueProjectID = project.id }
                Button("Activity (\((model.project(id: project.id)?.taskActivity ?? []).count { !$0.isRead }))", systemImage: "bell") { model.taskActivityProjectID = project.id }
            }.buttonStyle(WorkspaceButtonStyle(compact: true))
            Button("Review plans and results") { model.showExperience("Artifacts", project: project) }.buttonStyle(.link).font(.caption)
            if !tasks.isEmpty {
                Text("\(activeCount) active · \(attentionCount) need attention · \(tasks.count) in this project")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
    private var filters: some View {
        WorkspaceTabPicker(title: "Show agents", selection: $filter, options: Array(AgentTaskFilter.allCases),
                           label: { $0.rawValue }, fillsWidth: false)
    }

}

private struct AgentTaskCard: View {
    @Environment(AppModel.self) private var model
    let meta: SessionMeta
    let controller: SessionController?
    var rename: () -> Void
    private var presentation: AgentTaskPresentation {
        AgentTaskPresentation(meta: controller?.meta ?? meta, items: controller?.items ?? [], phase: controller?.phase ?? .idle,
                              approval: controller?.pendingApproval, activity: controller?.activity)
    }

    private var stateColor: Color { presentation.state.color }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: meta.agent == .claude ? "sparkle" : "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.accentColor).frame(width: 30, height: 30)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(controller?.meta.title ?? meta.title)
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        .help(controller?.meta.title ?? meta.title)
                    Button(action: rename) { Image(systemName: "pencil") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Rename agent")
                        .accessibilityLabel("Rename " + (controller?.meta.title ?? meta.title))
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        if controller?.phase == .running { ProgressView().controlSize(.mini) }
                        else { Circle().fill(stateColor).frame(width: 5, height: 5) }
                        Text(presentation.state.rawValue).font(.system(size: 11))
                    }
                    .foregroundStyle(stateColor)
                }
                if let controller, controller.isBusy {
                    Text(controller.progressLabel).lineLimit(1).foregroundStyle(.secondary)
                    WorkTiming(start: controller.turnStartedAt, last: controller.lastProgressAt)
                } else if let text = presentation.preview {
                    Text(text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { taskContext; Spacer(minLength: 4); taskActions }
                    VStack(alignment: .leading, spacing: 10) { taskContext; taskActions }
                }
                .controlSize(.small)
            }
        }
        .padding(16)
    }
    private var taskContext: some View {
        HStack(spacing: 6) {
            if let ticketID = meta.agentTask?.ticketID, let ticket = model.ticketLocation(ticketID)?.ticket {
                Button(ticket.key) { model.openTicket(ticketID) }.buttonStyle(.link).font(.system(size: 11))
            }
            Text((controller?.meta.agent ?? meta.agent).shortName + " · " + (meta.agentTask?.workspace == nil ? "Shared files" : "Isolated worktree"))
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
    private var taskActions: some View {
        HStack(spacing: 8) {
            if let workspace = meta.agentTask?.workspace {
                if workspace.status == .ready || workspace.status == .reviewed {
                    Button(workspace.status == .reviewed ? "Review complete" : "Review Changes") { Task { await model.openAgentReview(meta.id) } }.disabled(controller?.isBusy == true)
                } else { Text(workspace.status == .applied ? "Applied" : "Discarded").font(.caption).foregroundStyle(.secondary) }
            }
            if controller?.isBusy == true { Button("Stop", role: .destructive) { controller?.interrupt() } }
            Button(controller?.phase == .waitingForUser ? "Review Approval" : "Open Chat") { model.openAgentChat(meta.id) }
            if controller?.isBusy != true {
                Button("Results") { model.taskCompletionID = meta.id }
            }
            Button("Task details") { model.selectedAgentTaskIDs[meta.projectID] = meta.id }
        }
    }
}

struct LaunchAgentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: Project
    var initialPrompt = ""
    var initialName = ""
    var parentSessionID: UUID?
    var researchReference: ResearchTaskReference?
    var ticketLaunch: TicketAgentLaunch?
    var ticketMode: TicketStartMode?
    var onLaunched: ((SessionController) -> Void)?
    @State private var agent: AgentKind = AgentKind.availableProviders[0]
    @State private var selectedModel = ""
    @State private var mode: ApprovalMode = .ask
    @State private var prompt = ""
    @State private var name = ""
    @State private var includeFile = false
    @State private var isolated = true
    @State private var isGitProject: Bool?
    @State private var isLaunching = false
    @State private var launchTask: Task<Void, Never>?
    @State private var error: String?
    @FocusState private var taskFocused: Bool

    private var selectedFile: String? { model.editors[project.id]?.selectedDocument?.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(ticketMode?.rawValue ?? (ticketLaunch == nil ? "New agent" : "Start ticket work")).font(.system(size: 20, weight: .semibold))
                Text(ticketMode?.detail ?? "A new agent will work in \(project.name) with its own chat.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Picker("Agent", selection: $agent) {
                ForEach(AgentKind.availableProviders) { Text($0.shortName).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 18) {
                Picker("Model", selection: $selectedModel) {
                    Text(model.defaultModelLabel(for: agent, workflow: ticketLaunch == nil ? .agents : .ticketWork)).tag("")
                    ForEach(model.capabilities[agent]?.models.filter { $0.id != "default" } ?? []) { Text($0.name).tag($0.id) }
                }
                Picker("Permissions", selection: Binding(get: { mode.supported(by: agent) }, set: { mode = $0 })) {
                    ForEach(agent.approvalModes.filter { $0 != .bypass }) { Text($0.title(for: agent)).tag($0) }
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                TextField("Agent name (optional)", text: $name).textFieldStyle(.workspace)
                    .accessibilityLabel("Agent name")
                Text(name.isEmpty ? "Suggested name: \(AgentTaskName.suggested(from: prompt))" : "You can rename the agent later.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(ticketLaunch == nil ? "Task" : "Additional instructions (optional)").font(.system(size: 12, weight: .medium))
                if ticketLaunch != nil {
                    Text("The ticket description and linked notes are included automatically.").font(.caption).foregroundStyle(.secondary)
                }
                TextEditor(text: $prompt).font(.system(size: 13)).focused($taskFocused)
                    .scrollContentBackground(.hidden).padding(8)
                    .frame(height: 130).background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline) }
                    .overlay(alignment: .topLeading) {
                        if prompt.isEmpty {
                            Text(ticketLaunch == nil ? "For example: review the UI and fix the file navigation." : "Any extra guidance for this run…")
                                .font(.system(size: 13)).foregroundStyle(.tertiary).padding(13).allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel(ticketLaunch == nil ? "Agent task" : "Additional ticket instructions")
            }
            if let selectedFile {
                Toggle("Include selected file: \(selectedFile)", isOn: $includeFile)
                    .font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .help("\(selectedFile)\nThe agent will read the saved file in the project.")
            }
            Toggle("Use an isolated Git worktree", isOn: $isolated)
                .font(.system(size: 12))
                .disabled(isGitProject == false)
                .help("Git projects get a separate checkout. Review and apply changes from the Agents panel. Other folders use their existing files.")
                .background(SpaceContentMarker(name: "agent-launch-isolated"))
            if isGitProject == false {
                Text("This folder has no Git repository, so agents use the project files.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.attention) }
            AgentStatusLine(agent: agent)
            HStack {
                Text("Other agents can keep working.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { launchTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if ticketLaunch == nil { Button("Queue task") { enqueue() }.disabled(isLaunching || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                Button(isLaunching ? "Launching…" : ticketLaunch == nil ? "Launch Agent" : "Start work", action: launch)
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(isLaunching || (ticketLaunch == nil && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .background(SpaceContentMarker(name: ticketLaunch == nil ? "agent-launch-submit" : "ticket-launch-submit"))
            }
        }
        .padding(24).frame(width: 590)
        .onAppear {
            agent = model.workspace.preferences.defaultAgent
            prompt = ticketLaunch == nil ? initialPrompt : ""
            if ticketMode == .interactive { prompt = "Discuss the approach with me and wait for my go-ahead before changing files." }
            if ticketMode == .autonomous {
                prompt = "Implement the ticket, verify the result and report any blockers."
                mode = agent == .gemini ? .acceptEdits : .auto
            }
            name = initialName
            taskFocused = true
        }
        .task { isGitProject = await Git(environment: model.gitEnvironment).snapshot(at: project.url).isRepository; if isGitProject == false { isolated = false } }
        .onChange(of: agent) { _, _ in selectedModel = "" }
        .onDisappear { launchTask?.cancel() }
        .background(SpaceContentMarker(name: ticketLaunch == nil ? "agent-launch-form" : "ticket-launch-form"))
    }

    private func launch() {
        isLaunching = true
        error = nil
        var task = ticketLaunch.map { $0.prompt + (prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n\nAdditional instructions for this run:\n" + prompt) } ?? prompt
        if includeFile, let selectedFile { task += "\n\nStart with this project file: \(selectedFile)" }
        launchTask = Task {
            do {
                let opensChat = model.projectTabs[project.id] == .conversation
                let controller = try await model.launchAgent(in: project, agent: agent,
                    settings: AgentSettings(model: selectedModel.isEmpty ? nil : selectedModel, mode: mode), prompt: task, parentSessionID: parentSessionID, isolated: isolated, name: name, ticketLaunch: ticketLaunch)
                onLaunched?(controller)
                if ticketLaunch == nil {
                    if opensChat { model.openAgentChat(controller.id) }
                    else { model.showAgents(for: project) }
                }
                dismiss()
            } catch { self.error = error.localizedDescription; isLaunching = false }
        }
    }

    private func enqueue() {
        isLaunching = true; error = nil
        var task = prompt
        if includeFile, let selectedFile { task += "\n\nStart with this project file: \(selectedFile)" }
        Task {
            do {
                try await model.enqueueTask(in: project, agent: agent,
                    settings: AgentSettings(model: selectedModel.isEmpty ? nil : selectedModel, mode: mode), prompt: task,
                    name: name, isolated: isolated, parentSessionID: parentSessionID, research: researchReference)
                model.selectedAgentTaskIDs[project.id] = nil
                model.showAgents(for: project); dismiss()
            } catch { self.error = error.localizedDescription; isLaunching = false }
        }
    }
}
