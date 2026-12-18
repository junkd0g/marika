import MarikaCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false
    @State private var collapsedProjects = Set<UUID>()
    @State private var searchText = ""
    @State private var pendingSpaceDeletion: ProjectSpace?

    private var visibleProjects: [Project] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.spaceProjects.filter {
            query.isEmpty || $0.name.localizedStandardContains(query) || $0.path.localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            spaceSelector
            if expanded {
                SpaceSwitcher(visibleRows: 4, compact: true) { pendingSpaceDeletion = $0 }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    sidebarAction("Home", symbol: "house", selected: model.landingPage == .home, compact: true) { model.showHome() }
                        .background(SpaceContentMarker(name: "sidebar-home"))
                    sidebarAction("Search", symbol: "magnifyingglass", compact: true) { model.showsCommandPalette = true }
                        .overlay(alignment: .trailing) { Text("⌘K").font(.caption).foregroundStyle(.secondary).padding(.trailing, 12).allowsHitTesting(false) }
                    SpaceSidebarShortcuts(space: model.selectedSpace, compact: true) { shortcut in
                        shortcutContent(shortcut, compact: true)
                    } projects: {
                        projectList
                        if !model.selectedSpace.pinnedTools.isEmpty {
                            Text("Pinned").frame(maxWidth: .infinity, alignment: .leading).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.leading, 10).padding(.top, 16).padding(.bottom, 4)
                        }
                    }
                    .id(model.selectedSpace.id)
                    ForEach(model.selectedSpace.pinnedTools.filter { ![.design, .api, .containers].contains($0.panel) }) { tool in
                        sidebarAction(tool.title, symbol: tool.symbol, selected: tool.panel != nil && tool.panel == model.commandPanel, compact: true) {
                            model.openTool(tool)
                        }
                        .disabled(tool.requiresProject && model.selectedProject == nil)
                        .contextMenu { Button("Unpin " + tool.title) { model.changeCurrentSpace { $0.togglePin(tool) } } }
                    }
                    if !model.selectedSpace.pinnedFiles.isEmpty {
                        SpacePinnedContextButton(space: model.selectedSpace, compact: true)
                    }
                }.padding(.horizontal, 10).padding(.vertical, 6)
            }
            UsageFooter(compact: true)
        }
        .background(Theme.sidebar)
        .onChange(of: model.selectedSpace.id) { searchText = ""; expanded = false }
        .onChange(of: model.showsSpaceEditor) { expanded = false }
        .confirmationDialog("Delete “\(pendingSpaceDeletion?.name ?? "")”?", isPresented: Binding(
            get: { pendingSpaceDeletion != nil }, set: { if !$0 { pendingSpaceDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingSpaceDeletion) { space in
            if let destination = model.workspace.spaces.first(where: { $0.id != space.id }) {
                Button("Delete Space", role: .destructive) { model.deleteSpace(space.id, movingProjectsTo: destination.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { space in
            Text("Its projects, notes, tickets and pinned files will move to “\(model.workspace.spaces.first(where: { $0.id != space.id })?.name ?? "another space")”. Your files and conversations are kept.")
        }
    }

    private var spaceSelector: some View {
        let space = model.selectedSpace
        return HStack(spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: space.symbol).foregroundStyle(space.color.tint)
                    Text(space.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }.frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Switch Space").accessibilityLabel("Switch Space, " + space.name)
                .background(SpaceContentMarker(name: "space-selector"))
            Menu {
                SpaceMenuActions(space: space) { pendingSpaceDeletion = $0 }
            } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Space options")
        }.padding(.horizontal, 18).padding(.vertical, 8)
    }

    private var projectList: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Projects").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Text(String(model.spaceProjects.count)).font(.system(size: 10)).foregroundStyle(.tertiary).monospacedDigit()
                Spacer()
                Button { model.chooseProject() } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Open a project (⌘O)")
                    .accessibilityLabel("Open Project")
            }
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 3)
            if model.spaceProjects.count > 5 || !searchText.isEmpty {
                TextField("Filter projects", text: $searchText).textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 6).padding(.bottom, 4)
            }
            ForEach(visibleProjects) { project in
                let current = model.selectedProject?.id == project.id
                let open = current && !collapsedProjects.contains(project.id)
                HStack(spacing: 0) {
                    Button {
                        if open { collapsedProjects.insert(project.id) }
                        else { collapsedProjects.remove(project.id); model.openProject(project) }
                    } label: {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10)).frame(width: 22, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel((open ? "Collapse " : "Expand ") + project.name)
                    Button { collapsedProjects.remove(project.id); model.openProject(project) } label: { ProjectRow(project: project) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(current ? [.isSelected] : [])
                        .contextMenu {
                            Button("Open Project") { model.openProject(project) }
                            Button("Show Agents") { model.openProject(project, tab: .agents) }
                            Button("Launch Agent…") { model.showAgents(for: project, launch: true) }
                            Menu("Move to Space") {
                                ForEach(model.workspace.spaces.filter { $0.id != project.spaceID }) { space in
                                    Button { model.moveProject(project.id, toSpace: space.id) } label: { Label(space.name, systemImage: space.symbol) }
                                }
                                Divider()
                                Button("New Space…") { model.showSpaceEditor(movingProjectID: project.id) }
                            }
                            Divider()
                            Button("Reveal in Finder") { model.revealProject(project) }
                            Button("Remove from Marika", role: .destructive) { model.removeProject(project) }
                        }
                }
                .background(current && !open && model.commandPanel != nil ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                if open {
                    VStack(spacing: 2) {
                        sidebarAction("Overview", symbol: "square.grid.2x2", selected: model.landingPage == .overview, compact: true) {
                            model.showHome(overview: true)
                        }.background(SpaceContentMarker(name: "sidebar-overview"))
                        HStack(spacing: 0) {
                            sidebarAction("Conversations", symbol: "bubble.left", selected: model.commandPanel == .conversation, compact: true) {
                                model.switchPanel(.conversation)
                            }
                            Button(action: model.newSessionInCurrentProject) { Image(systemName: "square.and.pencil").frame(width: 26, height: 26) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("New chat").help("New chat")
                        }
                        sidebarAction("Tickets", symbol: "checklist", selected: model.ticketFilterID == project.id, compact: true) {
                            model.showTickets(for: project)
                        }.background(SpaceContentMarker(name: "sidebar-project-tickets"))
                    }.padding(.leading, 16)
                }
            }
            if model.isReady, visibleProjects.isEmpty {
                if model.spaceProjects.isEmpty {
                    sidebarAction("Open Project", symbol: "folder.badge.plus", compact: true, action: model.chooseProject)
                } else { Text("No matching projects").foregroundStyle(.secondary).padding(8) }
            }
        }
    }

    @ViewBuilder private func shortcutContent(_ shortcut: SpaceSidebarShortcut, compact: Bool) -> some View {
        switch shortcut {
        case .attention:
            spaceSection("Inbox", symbol: "tray", section: .attention,
                count: model.attentionItems.filter { model.project(id: $0.projectID)?.spaceID == model.selectedSpace.id }.count, compact: compact)
        case .notes:
            spaceSection("Notes", symbol: "doc.text", section: .notes, count: model.selectedSpace.notes.filter { !$0.archived }.count, compact: compact)
        case .tickets:
            spaceSection("All tickets", symbol: "rectangle.3.group", section: .tickets, count: model.selectedSpace.tickets.filter { !$0.archived && $0.status != .done }.count, compact: compact)
        case .design:
            projectShortcut("Design", symbol: "square.on.circle", panel: .design, marker: "design", help: "Open the design canvas for this project (⌘G)", compact: compact)
        case .containers:
            projectShortcut("Containers", symbol: "shippingbox", panel: .containers, marker: "containers", help: "Docker and Kubernetes (⌘E)", compact: compact)
        case .api:
            projectShortcut("API Client", symbol: "network", panel: .api, marker: "api", help: "Open the project's API requests (⌘7)", compact: compact)
        case .usage, .pinnedContext: EmptyView()
        }
    }

    private func projectShortcut(_ title: String, symbol: String, panel: ProjectPanel, marker: String, help: String, compact: Bool) -> some View {
        sidebarAction(title, symbol: symbol, selected: model.selectedSpace.section == .projects && model.commandPanel == panel, compact: compact) {
            if let tool = WorkspaceTool.find(panel.rawValue) { model.openTool(tool) }
        }
        .disabled(model.spaceProjects.isEmpty)
        .accessibilityLabel(title + " in " + model.selectedSpace.name)
        .help(help)
        #if DEBUG
            .background(DebugViewMarker(name: "sidebar-open-" + marker))
        #endif
    }

    private func spaceSection(_ title: String, symbol: String, section: SpaceSection, count: Int, compact: Bool) -> some View {
        Button { model.openSpaceSection(section) } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 16)
                Text(title)
                Spacer(minLength: 4)
                if count > 0 { Text(String(count)).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary) }
            }.font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, compact ? 6 : 9)
                .contentShape(Rectangle())
                .foregroundStyle(model.selectedSpace.section == section && model.ticketFilterID == nil ? Theme.action : Theme.ink)
                .background(model.selectedSpace.section == section && model.ticketFilterID == nil ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).accessibilityLabel(title + " in " + model.selectedSpace.name)
            .accessibilityAddTraits(model.selectedSpace.section == section && model.ticketFilterID == nil ? [.isSelected] : [])
            #if DEBUG
                .background(DebugViewMarker(name: "space-open-" + (section == .attention ? "attention" : section.rawValue.lowercased())))
            #endif
    }

    private func sidebarAction(_ title: String, symbol: String, selected: Bool = false, compact: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, compact ? 6 : 9).contentShape(Rectangle())
                .foregroundStyle(selected ? Theme.action : Theme.ink)
                .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).foregroundStyle(Theme.ink)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct SpaceMenuActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let space: ProjectSpace
    let requestDeletion: (ProjectSpace) -> Void

    var body: some View {
        Button("Open Space in New Window") {
            openWindow(value: WorkspaceWindowRequest(sourceID: model.windowID, spaceID: space.id))
        }
        .disabled(!model.isReady || model.workspaceLoadFailed)
        Divider()
        Button("Edit Space…") { model.showSpaceEditor(space.id) }
        Button("New Space…") { model.showSpaceEditor() }
        Divider()
        Button("Move Up") { model.reorderSpace(space.id, offset: -1) }
            .disabled(model.workspace.spaces.first?.id == space.id)
        Button("Move Down") { model.reorderSpace(space.id, offset: 1) }
            .disabled(model.workspace.spaces.last?.id == space.id)
        Divider()
        Button("Delete Space…", role: .destructive) { requestDeletion(space) }
            .disabled(model.workspace.spaces.count < 2)
    }
}

private struct SpaceSwitcher: View {
    @Environment(AppModel.self) private var model
    let visibleRows: Int
    let compact: Bool
    let requestDeletion: (ProjectSpace) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Spaces").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text(String(model.workspace.spaces.count)).font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
                Button { model.showSpaceEditor() } label: { Image(systemName: "plus") }
                    .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true)).help("New space")
                    .accessibilityLabel("New space")
                    #if DEBUG
                        .background(DebugViewMarker(name: "space-create"))
                    #endif
            }.padding(.horizontal, 16)
            ScrollViewReader { scroll in
                ScrollView(.vertical) {
                    VStack(spacing: 5) {
                        ForEach(model.workspace.spaces) { space in
                            SpaceSwitchButton(space: space, compact: compact, requestDeletion: requestDeletion).id(space.id)
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 2)
                }.scrollIndicators(.automatic)
                    .frame(height: CGFloat(min(model.workspace.spaces.count, visibleRows)) * (compact ? 43 : 53) - 1)
                    .onChange(of: model.selectedSpace.id, initial: true) { _, id in scroll.scrollTo(id, anchor: .center) }
            }
        }.padding(.top, compact ? 5 : 10).padding(.bottom, compact ? 5 : 12)
            .overlay(alignment: .top) { Divider().padding(.horizontal, 16) }
    }
}

private struct SpaceSwitchButton: View {
    @Environment(AppModel.self) private var model
    @State private var hovered = false
    let space: ProjectSpace
    let compact: Bool
    let requestDeletion: (ProjectSpace) -> Void

    private var selected: Bool { model.selectedSpace.id == space.id }
    private var projectCount: Int { model.workspace.projects(in: space.id).count }
    private var working: [SessionController] {
        let ids = Set(model.workspace.projects(in: space.id).map(\.id))
        return model.controllers.values.filter { ids.contains($0.meta.projectID) && $0.isBusy }
    }

    var body: some View {
        Button { model.selectSpace(space.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: space.symbol).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(space.color.tint).frame(width: 32, height: 32)
                    .background(Theme.surface.opacity(selected ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(space.name).font(.system(size: 12, weight: selected ? .semibold : .medium)).lineLimit(1)
                    Text("\(projectCount) \(projectCount == 1 ? "project" : "projects")")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if !working.isEmpty {
                    Circle().fill(working.contains { $0.phase == .waitingForUser } ? Theme.attention : .green)
                        .frame(width: 7, height: 7)
                }
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink)
                }
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: compact ? 38 : 48)
            .background(selected ? Theme.selection : hovered ? Theme.surface : .clear,
                in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Theme.hairline.opacity(0.6) : .clear) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Theme.ink).onHover { hovered = $0 }
        .accessibilityLabel(space.name + " space")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(space.name + " · \(projectCount) projects" + (working.isEmpty ? "" : " · \(working.count) agents active"))
        .contextMenu { SpaceMenuActions(space: space, requestDeletion: requestDeletion) }
        #if DEBUG
            .background(DebugViewMarker(name: "space-switch-" + space.id.uuidString))
        #endif
    }
}

private struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project

    private var active: [SessionController] {
        model.controllers.values.filter { $0.meta.projectID == project.id && $0.isBusy }
    }
    private var needsApproval: Bool { active.contains { $0.phase == .waitingForUser } }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(width: 18)
            Text(project.name).font(.system(size: 12.5, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if !active.isEmpty {
                Circle().fill(needsApproval ? Theme.attention : Color.green).frame(width: 5, height: 5)
                Text(String(active.count)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.trailing, 10).padding(.vertical, 7)
        .contentShape(Rectangle()).help(project.path).accessibilityLabel(project.name)
        #if DEBUG
            .background(DebugViewMarker(name: "project-row-" + project.id.uuidString))
        #endif
    }
}

/// Plan usage, so hitting a limit is never a surprise.
private struct UsageFooter: View {
    @Environment(AppModel.self) private var model
    @State private var showsUsage = false
    let compact: Bool

    private var sidebarTools: some View {
        HStack {
            Button(action: model.showTools) { Label("All tools", systemImage: "square.grid.2x2") }
                .background(SpaceContentMarker(name: "sidebar-tools"))
            Spacer()
            Button { model.openSpaceSection(.usage) } label: { Image(systemName: "chart.bar.xaxis").frame(width: 24, height: 24) }
                .help("Usage analytics").accessibilityLabel("Usage analytics")
                .background(SpaceContentMarker(name: "space-open-usage"))
        }.buttonStyle(.plain).font(.system(size: 13))
    }

    var body: some View {
        VStack(spacing: compact ? 7 : 12) {
            sidebarTools
            if !model.signedInUsageProviders.isEmpty {
                Button { showsUsage.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                        ForEach(model.signedInUsageProviders) { agent in
                            Text(agent.shortName).lineLimit(1)
                                .background(SpaceContentMarker(name: "sidebar-account-limit-" + agent.rawValue))
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .popover(isPresented: $showsUsage, arrowEdge: .top) {
                    AccountUsageView(compact: true)
                }
                .help("View remaining usage and reset times for signed-in providers")
            }
            HStack {
                Button { model.chooseProject() } label: {
                    Label("Open Project", systemImage: "folder.badge.plus")
                }
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .help("Settings")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
        }
        .padding(.horizontal, 14).padding(.vertical, compact ? 9 : 14)
        .overlay(alignment: .top) { Divider() }
    }
}
