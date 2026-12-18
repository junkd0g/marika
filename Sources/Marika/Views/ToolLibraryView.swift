import MarikaCore
import SwiftUI

extension WorkspaceTool {
    var symbol: String {
        if let panel { return panel.symbol }
        switch id {
        case "Notes": return "doc.text"
        case "Tickets": return "rectangle.3.group"
        default: return "books.vertical"
        }
    }
    var requiresProject: Bool { panel != nil || id == "Knowledge" }
}

struct ToolLibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var filter = "All"
    @State private var selection: String?
    private var space: ProjectSpace { model.selectedSpace }
    private var tools: [WorkspaceTool] {
        let source: [WorkspaceTool]
        switch filter {
        case "Recent": source = (space.recentTools ?? []).compactMap(WorkspaceTool.find)
        case "Pinned": source = space.pinnedTools
        default: source = WorkspaceTool.library.filter { filter == "All" || $0.group.rawValue == filter }
        }
        return source.filter { $0.matches(query) }
    }
    private var groups: [String] {
        ["All", "Pinned", "Recent"] + WorkspaceTool.Group.allCases.map(\.rawValue)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search tools, e.g. Kubernetes or diff", text: $query)
                    .textFieldStyle(.plain).focused($focused).onSubmit(openSelection)
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close tools")
            }.font(.system(size: 16)).padding(18)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 4) {
                    ForEach(groups, id: \.self) { category in
                        if category == "Plan" { Divider().padding(.vertical, 8) }
                        Button { filter = category } label: {
                            Label(category == "All" ? "All tools" : category, systemImage: groupSymbol(category))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(9).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .foregroundStyle(filter == category ? Theme.action : Theme.ink)
                            .background(filter == category ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityAddTraits(filter == category ? [.isSelected] : [])
                    }
                    Spacer()
                }.padding(12).frame(width: 156).background(Theme.panel)
                Divider()
                List(selection: $selection) {
                    if filter == "All" {
                        ForEach(WorkspaceTool.Group.allCases, id: \.self) { group in
                            let matches = tools.filter { $0.group == group }
                            if !matches.isEmpty {
                                Section(group.rawValue) { ForEach(matches) { tool in toolRow(tool) } }
                            }
                        }
                    } else { ForEach(tools) { tool in toolRow(tool) } }
                }
            .listStyle(.plain)
            .overlay {
                if tools.isEmpty {
                    ContentUnavailableView("No tools here", systemImage: "square.grid.2x2", description:
                        Text(filter == "Pinned" ? "Choose All and pin tools to keep them in this Space." : "Choose All or try another search."))
                }
            }
            }
            Divider()
            HStack {
                if let project = model.selectedProject {
                    Label(project.name, systemImage: "folder").lineLimit(1)
                    Spacer()
                    Text("↑ ↓ Navigate    ↩ Open")
                    Spacer()
                    Text("Pin tools to " + space.name)
                } else {
                    Text("Open a project to use project tools.")
                    Spacer()
                    Button("Open Project…") { model.pendingPaletteAction = model.chooseProject; dismiss() }
                }
            }.foregroundStyle(.secondary).font(.callout).padding(14)
        }
        .frame(width: 650, height: 500).background(Theme.canvas)
        .onAppear { focused = true; selection = tools.first?.id }
        .onChange(of: tools.map(\.id)) { selection = tools.first?.id }
        .onExitCommand { dismiss() }
        .background(SpaceContentMarker(name: "tool-library"))
    }

    private func groupSymbol(_ category: String) -> String {
        switch category {
        case "Pinned": "pin"
        case "Recent": "clock"
        case "Plan": "list.bullet"
        case "Design": "pencil.and.ruler"
        case "Build": "hammer"
        case "Verify": "checkmark.circle"
        case "Operate": "shippingbox"
        default: "square.grid.2x2"
        }
    }

    private func toolRow(_ tool: WorkspaceTool) -> some View {
        let pinned = space.pinnedTools.contains(tool)
        return HStack(spacing: 12) {
            Button { choose(tool) } label: {
                HStack(spacing: 12) {
                    WorkspaceGlyph(name: tool.symbol, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tool.title).font(.system(size: 13, weight: .medium))
                        Text(tool.summary).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(tool.requiresProject && model.selectedProject == nil)
                .background(SpaceContentMarker(name: "tool-open-" + tool.id))
            Button { model.changeCurrentSpace { $0.togglePin(tool) } } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .foregroundStyle(pinned ? Theme.action : .secondary).frame(width: 26, height: 26)
            }.buttonStyle(.plain).help((pinned ? "Unpin " : "Pin ") + tool.title)
                .accessibilityLabel((pinned ? "Unpin " : "Pin ") + tool.title)
                .background(SpaceContentMarker(name: "tool-pin-" + tool.id))
        }.padding(.vertical, 5).tag(tool.id)
    }

    private func move(_ step: Int) {
        guard !tools.isEmpty else { return }
        let index = tools.firstIndex { $0.id == selection } ?? 0
        selection = tools[min(tools.count - 1, max(0, index + step))].id
    }
    private func openSelection() {
        if let tool = tools.first(where: { $0.id == selection }) ?? tools.first { choose(tool) }
    }
    private func choose(_ tool: WorkspaceTool) {
        guard !tool.requiresProject || model.selectedProject != nil else { return }
        model.pendingPaletteAction = { model.openTool(tool) }
        dismiss()
    }
}
