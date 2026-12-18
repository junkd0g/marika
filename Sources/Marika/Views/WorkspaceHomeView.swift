import MarikaCore
import SwiftUI

struct WorkspaceHomeView: View {
    @Environment(AppModel.self) private var model
    let overview: Bool
    @State private var showAllLayouts = false
    @State private var targetID: UUID?
    @State private var factorySettingsProject: Project?
    @State private var preparing = false
    @State private var error: String?

    private var projects: [Project] {
        if overview, let project = model.selectedProject { return [project] }
        return model.spaceProjects
    }
    private var project: Project? {
        projects.first { $0.id == targetID } ?? model.selectedProject ?? projects.first
    }
    private var projectIDs: Set<UUID> { Set(projects.map(\.id)) }
    private var recent: [SessionMeta] {
        let ids = projectIDs
        return model.workspace.sessions.filter {
            ids.contains($0.projectID) && ($0.hasDraft || $0.title != "New session") &&
                $0.agentTask?.automationRunID == nil && $0.agentTask?.codeReviewRunID == nil &&
                $0.agentTask?.workspace?.status != .discarded && model.controllers[$0.id]?.isBusy != true
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    private var active: [SessionController] {
        let ids = projectIDs
        return model.controllers.values.filter { ids.contains($0.meta.projectID) && $0.isBusy }
            .sorted { ($0.turnStartedAt ?? .distantPast) > ($1.turnStartedAt ?? .distantPast) }
    }
    private var attention: [AttentionItem] {
        let ids = projectIDs
        return model.attentionItems.filter { ids.contains($0.projectID) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SpaceContentHeader(title: overview ? "Overview" : "Home", space: model.selectedSpace) {
                Button("All tools", systemImage: "square.grid.2x2", action: model.showTools)
                    .buttonStyle(WorkspaceButtonStyle(kind: .quiet))
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if let project {
                        if overview { projectActions(project) } else { draftBox(project) }
                        if needsAttention { inbox }
                        running
                        history
                        if !overview { layouts(project) }
                        if !needsAttention {
                            Button { model.openSpaceSection(.attention) } label: {
                                Label("Inbox clear · No pending requests", systemImage: "checkmark.circle")
                            }.buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
                        }
                    } else {
                        ContentUnavailableView {
                            Label("Start with a project", systemImage: "folder.badge.plus")
                        } description: {
                            Text("Choose a folder to start a conversation, edit code or plan a task in this Space.")
                        } actions: {
                            Button("Open Project…", action: model.chooseProject).buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        }
                    }
                }.frame(maxWidth: 750, alignment: .leading).padding(32).frame(maxWidth: .infinity)
            }
        }.background(Theme.canvas)
            .sheet(item: $factorySettingsProject) { project in
                TicketDeliverySettingsView(projectID: project.id, start: nil,
                    draft: project.ticketDeliveryDefaults ?? model.newDeliveryDefaults())
            }
            .background(SpaceContentMarker(name: overview ? "project-overview" : "workspace-home"))
    }

    private func draftBox(_ project: Project) -> some View {
        let draft = Binding(get: { model.homeDrafts[project.id] ?? "" }, set: { model.homeDrafts[project.id] = $0 })
        return VStack(alignment: .leading, spacing: 15) {
            Text(overview ? project.name : "What would you like to work on?")
                .font(.custom("Georgia", size: 30, relativeTo: .title)).tracking(-0.6)
            VStack(alignment: .leading, spacing: 18) {
                TextField("Describe a task or ask a question…", text: draft, axis: .vertical)
                    .lineLimit(2...6).textFieldStyle(.plain).font(.system(size: 15))
                    .disabled(preparing)
                    .background(SpaceContentMarker(name: "home-prompt"))
                HStack {
                    WorkspaceSelect(title: "Project", selection: Binding(get: { project.id }, set: { targetID = $0 }),
                        options: projects.map(\.id), label: { model.project(id: $0)?.name ?? "Project" },
                        symbol: "folder", height: 34).frame(maxWidth: 195).disabled(preparing)
                    Spacer()
                    Button("Create ticket") { createTicket(project, text: draft.wrappedValue) }
                        .buttonStyle(WorkspaceButtonStyle(kind: .quiet))
                        .disabled(preparing || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .background(SpaceContentMarker(name: "home-create-ticket"))
                    Button("Continue in Chat", systemImage: "arrow.right") {
                        let text = draft.wrappedValue
                        preparing = true
                        Task {
                            defer { preparing = false }
                            if await model.prepareChat(text, in: project) {
                                if draft.wrappedValue == text { model.homeDrafts[project.id] = nil }
                            } else { error = "Couldn't prepare this chat. Your text is still here." }
                        }
                    }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(preparing || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Review the draft and choose permissions in Chat before sending.")
                        .background(SpaceContentMarker(name: "home-continue"))
                }
            }.workspaceCard()
            if let error { Text(error).foregroundStyle(Theme.attention) }
        }
    }

    private func projectActions(_ project: Project) -> some View {
        let tickets = model.selectedSpace.tickets.filter { $0.projectID == project.id && !$0.archived && $0.status != .done }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                WorkspaceGlyph(name: "folder", size: 46)
                Text(project.name).font(.title.bold()).lineLimit(1)
                Spacer()
                Button("Project settings", systemImage: "slider.horizontal.3") { model.openProjectSettings(project) }
                    .buttonStyle(WorkspaceButtonStyle())
            }.padding(.bottom, 14)
            if project.runtime == nil {
                HStack(spacing: 14) {
                    WorkspaceGlyph(name: "point.3.connected.trianglepath.dotted")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Software Factory").font(.headline)
                        if let team = project.ticketDeliveryDefaults {
                            Text("\(team.implementer.provider.shortName) · \(team.reviewers.count) reviewers · \(team.testers.count) QA agents")
                        } else { Text("Choose who scopes, implements, reviews and tests each ticket.") }
                    }.font(.callout)
                    Spacer()
                    Button(project.ticketDeliveryDefaults == nil ? "Set up team" : "Edit team") { factorySettingsProject = project }
                        .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        .background(SpaceContentMarker(name: "overview-factory-settings"))
                }.padding(18).background(Theme.selection, in: RoundedRectangle(cornerRadius: 14)).padding(.bottom, 16)
            }
            HStack {
                heading("Open tickets", count: tickets.count)
                Spacer()
                Button("View board") { model.showTickets(for: project) }.buttonStyle(.link)
                Button("New ticket", systemImage: "plus") { createTicket(project, text: "") }.buttonStyle(WorkspaceButtonStyle(compact: true))
            }
            if tickets.isEmpty { Text("No open tickets in " + project.name).foregroundStyle(.secondary) }
            ForEach(tickets.sorted { $0.updatedAt > $1.updatedAt }.prefix(4)) { ticket in
                row("checklist", ticket.key + "  " + ticket.displayTitle, ticket.status.rawValue) { model.openTicket(ticket.id) }
            }
            if let error { Text(error).foregroundStyle(Theme.attention) }
        }
    }

    private func createTicket(_ project: Project, text: String) {
        let spaceID = model.selectedSpace.id
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = model.addSpaceTicket(in: spaceID) else {
            error = "Couldn’t create a ticket. Your text is still here."
            return
        }
        model.updateSpaceTicket(id, in: spaceID) { ticket in
            ticket.projectID = project.id
            let firstLine = content.prefix { !$0.isNewline }
            let title = String(firstLine.prefix(120))
            ticket.title = title
            ticket.body = firstLine.count > 120 ? content : String(content.dropFirst(title.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !content.isEmpty { model.homeDrafts[project.id] = nil }
        model.showTickets(for: project)
        model.spaceTicketSelections[spaceID] = id
    }

    private var needsAttention: Bool {
        !attention.isEmpty || projects.contains { project in
            if project.pipelineRuns?.last?.status.hasPrefix("Failed") == true { return true }
            guard let hosting = model.projectRuntimeTools[project.id]?.hosting, hosting.kind == .pullRequest else { return false }
            return hosting.items.contains { ["open", "opened"].contains($0.state.lowercased()) }
        }
    }

    private var inbox: some View {
        let items = attention
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                heading("Needs your attention")
                Spacer()
                Button("Open Inbox") { model.openSpaceSection(.attention) }.buttonStyle(.link)
            }
            ForEach(items.prefix(4)) { item in
                row("tray", item.title, item.kind.rawValue, tint: Theme.attention) { model.openAttentionItem(item) }
            }
            ForEach(projects) { project in
                if let last = project.pipelineRuns?.last, last.status.hasPrefix("Failed") {
                    row("exclamationmark.triangle", last.title, project.name + " · Pipeline failed", tint: Theme.attention) {
                        model.openProject(project, tab: .pipelines)
                    }
                }
                if let hosting = model.projectRuntimeTools[project.id]?.hosting, hosting.kind == .pullRequest {
                    ForEach(hosting.items.filter { ["open", "opened"].contains($0.state.lowercased()) }.prefix(3)) { item in
                        row("arrow.triangle.branch", item.title, project.name + " · Open PR #\(item.number)") {
                            hosting.selectedID = item.id
                            model.openProject(project, tab: .hosting)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var running: some View {
        let sessions = active
        let runs = projects.flatMap { $0.workflowRuns ?? [] }.filter(\.active)
        let sessionIDs = Set(runs.flatMap { $0.steps.compactMap(\.sessionID) })
        let pipelines = projects.filter { model.projectRuntimeTools[$0.id]?.pipeline?.active != nil }
        if !sessions.isEmpty || !runs.isEmpty || !pipelines.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading("In progress")
                ForEach(sessions.filter { !sessionIDs.contains($0.id) }) { controller in
                    VStack(alignment: .leading, spacing: 4) {
                        row("bubble.left", controller.meta.title, controller.progressLabel) { model.openAgentChat(controller.id) }
                        HStack {
                            WorkTiming(start: controller.turnStartedAt, last: controller.lastProgressAt)
                            Spacer()
                            Button("Stop") { controller.interrupt() }.buttonStyle(.link)
                        }
                    }
                }
                ForEach(runs) { run in
                    row("point.3.connected.trianglepath.dotted", run.name, run.steps.first { $0.status == .running }?.step.name ?? run.status.rawValue.capitalized) {
                        if let id = run.ticketID { model.openTicket(id) }
                        else if let owner = projects.first(where: { $0.workflowRuns?.contains(run) == true }) {
                            model.openProject(owner, tab: .workflows)
                        }
                    }
                    WorkTiming(start: run.createdAt, last: run.updatedAt)
                }
                ForEach(pipelines) { project in
                    if let runner = model.projectRuntimeTools[project.id]?.pipeline, let job = runner.active {
                        row("terminal", job.title, project.name + " · Local pipeline") { model.openProject(project, tab: .pipelines) }
                        WorkTiming(start: job.date, last: runner.lastOutputAt)
                    }
                }
                Label("You can switch projects. Keep Marika running to continue local work.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var history: some View {
        let chats = recent
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                heading(overview ? "Conversations" : "Pick up where you left off")
                Spacer()
                if overview { Button("New chat", systemImage: "plus", action: model.newSessionInCurrentProject).buttonStyle(.link) }
            }
            ForEach(chats.prefix(5)) { session in
                row(session.hasDraft ? "pencil" : "bubble.left", session.hasDraft && session.title == "New session" ? session.draft?.text ?? "Draft" : session.title,
                    (model.project(id: session.projectID)?.name ?? "") + (session.hasDraft ? " · Resume draft" : " · Resume")) { model.openAgentChat(session.id) }
                    .workspaceCard(padding: 12)
            }
            if chats.isEmpty {
                Text("Recent conversations and drafts will appear here.").foregroundStyle(.secondary)
            }
        }
    }

    private func layouts(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                heading("Layouts")
                Spacer()
                Button(showAllLayouts ? "Show less" : "See all") { showAllLayouts.toggle() }.buttonStyle(.link)
                    .background(SpaceContentMarker(name: "home-all-layouts"))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                ForEach(showAllLayouts ? WorkspaceFocus.allCases : [.fix, .web, .review]) { focus in
                    Button {
                        model.applyViewPreset(focus.preset, project: project)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            WorkspaceGlyph(name: focus.symbol)
                            Text(focus.rawValue).fontWeight(.semibold)
                            Text(focus.detail).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).workspaceCard(padding: 14)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).background(SpaceContentMarker(name: "home-layout-" + focus.id))
                }
            }
        }
    }

    private func heading(_ title: String, count: Int? = nil) -> some View {
        HStack {
            Text(title).font(.system(size: 15, weight: .semibold))
            if let count { Text(count.formatted()).foregroundStyle(.secondary) }
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, tint: Color = .secondary,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
                Text(title).lineLimit(1)
                Spacer(minLength: 12)
                Text(detail).font(.callout).lineLimit(1).foregroundStyle(tint)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.font(.system(size: 13)).padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct WorkTiming: View {
    let start: Date?
    let last: Date?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                if let start { Text(Format.duration(seconds: max(0, context.date.timeIntervalSince(start)))) }
                if let last {
                    let seconds = max(0, context.date.timeIntervalSince(last))
                    Text(seconds < 5 ? "Updated just now" : "Last update " + Format.duration(seconds: seconds) + " ago")
                        .foregroundStyle(seconds >= 90 ? Theme.attention : .secondary)
                }
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
