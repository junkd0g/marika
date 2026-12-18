import MarikaCore
import SwiftUI

struct WorkspacePresetMenu: View {
    @Environment(AppModel.self) private var model
    let project: Project
    var body: some View {
        Menu {
            let selected = model.layout(for: project.id).panel
            let suggested = WorkspaceFocus.allCases.filter { $0.preset.primary == selected || $0.preset.secondary == selected }
            if !suggested.isEmpty {
                Section("With " + selected.title) {
                    ForEach(suggested) { focus in
                        Button { model.applyViewPreset(focus.preset, project: project) } label: {
                            Label(focus.rawValue + " · " + focus.detail, systemImage: focus.symbol)
                        }
                    }
                }
                Divider()
            }
            ForEach(WorkspaceFocus.allCases.filter { !suggested.contains($0) }) { focus in
                Button { model.applyViewPreset(focus.preset, project: project) } label: { Label(focus.rawValue + " · " + focus.detail, systemImage: focus.symbol) }
            }
            if let presets = model.project(id: project.id)?.viewPresets, !presets.isEmpty {
                Divider()
                ForEach(presets) { preset in Button(preset.name) { model.applyViewPreset(preset, project: project) } }
                Menu("Remove saved layout") {
                    ForEach(presets) { preset in Button(preset.name) { model.updateProject(project.id) { $0.viewPresets?.removeAll { $0.id == preset.id } } } }
                }
            }
            Divider()
            Button("Save current layout…") { model.promptForViewPreset(project: project) }
        } label: { Label("Layout", systemImage: "rectangle.3.group") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Focused workspace layouts").accessibilityLabel("Workspace layouts")
        #if DEBUG
        .background(DebugViewMarker(name: "workspace-layouts"))
        #endif
    }
}
