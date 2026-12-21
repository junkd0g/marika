import MarikaCore
import SwiftUI

struct WorkspaceHeader: View {
    static let height: CGFloat = 52
    @Environment(AppModel.self) private var model
    let project: Project
    let selection: AppModel.ProjectTab
    let tabDrop: WorkspaceTabDrop
    var activeAgents: Int
    var select: (AppModel.ProjectTab) -> Void
    var launchAgent: () -> Void
    @State private var changeCount: Int?
    @State private var hovered: AppModel.ProjectTab?

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { model.showsProjectSidebar.toggle() } label: { Image(systemName: "sidebar.left") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(model.showsProjectSidebar ? "Hide projects" : "Show projects")
                        .help(model.showsProjectSidebar ? "Hide projects" : "Show projects")
                    navigation
                    if layout.secondary != nil {
                        ExitSplitButton(compact: geometry.size.width < 580) { model.setSplit(nil) }
                            .background(SpaceContentMarker(name: "workspace-exit-split"))
                    }
                    newViewMenu(showsTitle: geometry.size.width >= 630)
                    WorkspacePresetMenu(project: project)
                    Menu {
                        Menu("Split with") {
                            ForEach(ProjectPanel.allCases.filter { $0 != selection }, id: \.self) { panel in
                                Button(panel.title) { model.setSplit(panel) }
                            }
                        }
                        if model.layout(for: project.id).secondary != nil {
                            Divider()
                            Button(model.layout(for: project.id).stacked ? "Side by Side" : "Stack Vertically") {
                                let saved = model.layout(for: project.id)
                                model.setSplit(saved.secondary, stacked: !saved.stacked)
                            }
                            Button("Exit Split") { model.setSplit(nil) }
                        }
                        Divider()
                        Button("Changes…") { model.switchPanel(.changes) }
                        Button(model.showsInspector ? "Hide Change Inspector" : "Show Change Inspector") { model.showsInspector.toggle() }
                        Button("Checkpoints…") { model.showExperience("Recovery", project: project) }
                        Button("Runtime Debugging…") { model.showExperience("Debug", project: project) }
                        Button("Deliverables, Plans and Artifacts…") { model.showExperience("Artifacts", project: project) }
                        Button("Terminal…") { model.openTerminal() }
                        Button("Connections…") { model.openProjectSettings(project, section: "MCP") }
                        Button("Task Queue…") { model.taskQueueProjectID = project.id }
                        Button("Task Activity…") { model.taskActivityProjectID = project.id }
                        Button("Project Settings…") { model.openProjectSettings(project) }
                        Divider()
                        Button("Search Project…") { model.showsProjectSearch = true }
                        Button("Preview Settings and Logs…") { model.openPreviewSettings(for: project) }
                        Menu("Repositories") { repositoryActions }
                        Button(model.projectRuntimeTools[project.id]?.preview?.isActive == true ? "Stop Preview" : "Run Preview") {
                            let preview = model.preview(for: project)
                            if preview.isActive { preview.stop() } else { model.runPreview(for: project) }
                        }
                        Button("Command Palette…") { model.showsCommandPalette = true }
                        Button("Launch Agent…", action: launchAgent)
                        FullScreenWindowActions()
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Project actions").help("Project actions, repositories and settings")
                    if geometry.size.width >= 460 {
                        PreviewStatusButton(project: project)
                    }
                    if selection == .conversation, layout.secondary == nil, geometry.size.width >= 540 {
                        Button { model.showsInspector.toggle() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sidebar.right")
                                if geometry.size.width > 640 { Text("Changes") }
                                if let changeCount { Text(changeCount.formatted()).monospacedDigit() }
                            }.font(.callout).foregroundStyle(model.showsInspector ? Theme.action : .primary)
                        }
                        .task(id: changeRevision) { await countChanges() }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Toggle changes").help("Show or hide changes (⌥⌘I)")
                    }
                }
                .padding(.horizontal, 16)
                .frame(width: geometry.size.width, height: Self.height)
            }
        }
        .frame(height: Self.height)
        .background(Theme.chrome)
        #if DEBUG
            .background(DebugViewMarker(name: "workspace-header"))
        #endif
    }

    private func newViewMenu(showsTitle: Bool) -> some View {
        Button(action: model.showTools) {
            if showsTitle { Label("Tools", systemImage: "plus") }
            else { Image(systemName: "plus").frame(width: 24, height: 30) }
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Open a view").help("Find a tool or drag an open tab to a workspace edge to split.")
        .background(SpaceContentMarker(name: "workspace-new-view"))
    }

    @ViewBuilder private var repositoryActions: some View {
        ForEach(project.repositoryURLs, id: \.path) { url in
            Button { model.selectRepository(url, project: project) } label: {
                Label(url.lastPathComponent, systemImage: url == project.editorURL ? "checkmark" : "folder")
            }
        }
        Divider()
        Button("Attach Repository…") { model.attachRepository(to: project) }
    }

    private var layout: ProjectLayout { model.layout(for: project.id) }
    private var openTabs: [ProjectPanel] { layout.openTabs }

    private var changeRevision: String {
        let session = model.selectedSessionID.flatMap { model.controllers[$0] }
        return project.id.uuidString + (session?.meta.id.uuidString ?? "") + "-\(session?.changeCount ?? 0)"
    }

    private func countChanges() async {
        changeCount = nil
        guard project.runtime == nil, let id = model.selectedSessionID else { return }
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled else { return }
        let snapshot = await Git(environment: model.gitEnvironment).snapshot(at: project.url)
        guard !Task.isCancelled, snapshot.error == nil else { return }
        let calls = model.controllers[id]?.items.compactMap(\.tool) ?? []
        changeCount = snapshot.isRepository ? snapshot.changes.count :
            Set(calls.filter { $0.status == .succeeded }.flatMap(\.diff).map(\.path)).count
    }

    private var navigation: some View {
        let tabs = layout.tabStrip
        let pinned = tabs.first ?? .conversation
        let remaining = tabs.filter { $0 != selection && $0 != pinned }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(tabs, id: \.self) { tab in tabItem(tab) }
            }.fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 4) {
                tabItem(pinned, compact: true)
                if selection != pinned { tabItem(selection, compact: true) }
                if !remaining.isEmpty {
                    Menu {
                        ForEach(remaining, id: \.self) { tab in
                            let title = layout.splitTabs?.other(than: tab).map { tab.title + " + " + $0.title } ?? tab.title
                            Button { select(tab) } label: { Label(title, systemImage: tab.symbol) }
                        }
                        Menu("Open in Split View") {
                            ForEach(remaining, id: \.self) { tab in
                                Button(tab.title) { model.openProjectSplit(with: tab) }
                            }
                        }
                    } label: {
                        Image(systemName: "square.stack").overlay(alignment: .topTrailing) {
                            Text(remaining.count.formatted()).font(.caption2).offset(x: 9, y: -6)
                        }.padding(.horizontal, 6)
                    }.menuStyle(.borderlessButton).fixedSize().help("More tabs")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .background(SpaceContentMarker(name: "workspace-tabs"))
    }

    @ViewBuilder private func tabItem(_ tab: ProjectPanel, compact: Bool = false) -> some View {
        if let pair = layout.splitTabs, pair.first == tab {
            HStack(spacing: 0) {
                tabButton(pair.first, iconOnly: compact)
                Divider().frame(height: 17)
                tabButton(pair.second, iconOnly: compact)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selection == tab ? Theme.action.opacity(0.45) : Theme.hairline) }
        } else {
            tabButton(tab)
        }
    }

    private func tabButton(_ tab: AppModel.ProjectTab, iconOnly: Bool = false) -> some View {
        let paired = layout.splitTabs?.contains(tab) == true
        let focused = model.focusedPanels[project.id]
        let selected = layout.secondary != nil && focused == layout.secondary ? tab == focused : selection == tab
        let drag = WorkspaceTabDrag(projectID: project.id, panel: tab)
        let interaction = WorkspaceTabInteraction(drop: tabDrop, canSplit: openTabs.count > 1, select: { select(tab) }) { edge in
            model.splitProjectTab(drag, at: edge)
        }
        let shortcut = tab.hasShortcut ? " (\(tab.shortcutLabel))" : ""
        let help = "\(tab.title)\(shortcut). Right-click for split options or drag to a workspace edge."
        let button = HStack(spacing: 4) {
            Button { select(tab) } label: {
                HStack(spacing: 6) {
                    Image(systemName: tab.symbol).font(.system(size: 12, weight: .medium))
                    if !iconOnly { Text(tab.title).font(.system(size: 12.5, weight: selected ? .semibold : .medium)).lineLimit(1) }
                    if tab == .agents, activeAgents > 0 {
                        Text(String(activeAgents)).font(.system(size: 9, weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, 4).padding(.vertical, 1).background(Theme.selection, in: Capsule())
                    }
                }
                .foregroundStyle(selected ? Theme.ink : .secondary)
                .frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(MiddleClickTarget { select(tab) })
            .overlay {
                interaction.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .help(help)
            .accessibilityLabel(tab.title + " tab")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            if tab != .conversation {
                Button { model.closeProjectTab(tab) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(selected || hovered == tab ? 1 : 0.5)
                .help("Close \(tab.title) tab").accessibilityLabel("Close \(tab.title) tab")
                #if DEBUG
                    .background(DebugViewMarker(name: "workspace-close-" + tab.rawValue.lowercased()))
                #endif
            }
        }
        .padding(.leading, 10).padding(.trailing, tab == .conversation ? 10 : 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovered == tab ? Theme.surface : .clear))
        .overlay(alignment: .bottom) { if selected { Capsule().fill(Theme.action).frame(height: 2) } }
        .onHover { hovered = $0 ? tab : nil }
        .contextMenu {
            if paired {
                Button("Exit Split") { model.setSplit(nil) }
            } else if tab != selection {
                Button("Open in Split View", systemImage: "rectangle.split.2x1") { model.openProjectSplit(with: tab) }
            }
            Menu("Split Position") {
                ForEach(ProjectSplitEdge.allCases, id: \.self) { edge in
                    Button("Split \(tab.title) \(edge.rawValue)") {
                        model.splitProjectTab(drag, at: edge)
                    }
                }
            }.disabled(openTabs.count < 2)
            Divider()
            Button("Close Tab") { model.closeProjectTab(tab) }.disabled(tab == .conversation)
            Button("Close Other Tabs") { model.closeOtherProjectTabs(keeping: tab) }.disabled(openTabs.count < 2)
            Divider()
            Button("Move Tab Left") { model.moveProjectTab(tab, offset: -1) }
                .disabled(tab == .conversation || openTabs.firstIndex(of: tab) == 1)
            Button("Move Tab Right") { model.moveProjectTab(tab, offset: 1) }
                .disabled(tab == .conversation || openTabs.last == tab)
        }
        #if DEBUG
            return button.background(DebugViewMarker(name: "workspace-tab-" + tab.rawValue.lowercased()))
        #else
            return button
        #endif
    }
}

struct ExitSplitButton: View {
    var compact = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "rectangle.split.2x1.slash")
                if !compact { Text("Exit Split") }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8).frame(height: 28)
            .foregroundStyle(Theme.action)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Exit Split").help("Exit Split and keep both tabs open")
    }
}

extension AppModel.ProjectTab {
    var symbol: String {
        switch self {
        case .conversation: "bubble.left.and.bubble.right"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .browser: "globe"
        case .agents: "person.2"
        case .stats: "chart.bar.xaxis"
        case .changes: "arrow.triangle.branch"
        case .review: "checklist"
        case .terminal: "terminal"
        case .api: "network"
        case .research: "books.vertical"
        case .pipelines: "point.3.connected.trianglepath.dotted"
        case .design: "square.on.circle"
        case .containers: "shippingbox"
        case .qa: "checklist"
        case .devices: "iphone"
        case .iphone: "swift"
        case .workflows: "arrow.triangle.branch"
        case .hosting: "point.3.connected.trianglepath.dotted"
        }
    }
}
