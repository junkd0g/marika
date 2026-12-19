import MarikaCore
import SwiftUI

extension ProjectSpaceColor {
    var tint: Color {
        switch self {
        case .blue: .blue
        case .violet: .purple
        case .teal: .teal
        case .amber: .orange
        case .rose: .pink
        case .graphite: .secondary
        }
    }
}

struct SpaceEditorRequest: Identifiable {
    let id = UUID()
    let spaceID: UUID?
    let projectID: UUID?
}

struct SpaceEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let request: SpaceEditorRequest
    private let movingProject: String?
    @State private var name: String
    @State private var color: ProjectSpaceColor
    @State private var symbol: String
    @State private var showsAppearance: Bool
    @State private var saveFailed = false
    @FocusState private var nameFocused: Bool

    init(request: SpaceEditorRequest, space: ProjectSpace?, movingProject: String?) {
        self.request = request
        self.movingProject = movingProject
        _name = State(initialValue: space?.name ?? "")
        _color = State(initialValue: space?.color ?? .violet)
        _symbol = State(initialValue: space?.symbol ?? "briefcase.fill")
        _showsAppearance = State(initialValue: request.spaceID != nil)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validName: Bool { !trimmedName.isEmpty && trimmedName.count <= 40 }
    private var isCreating: Bool { request.spaceID == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(color.tint)
                    .frame(width: 44, height: 44).background(color.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(isCreating ? "New Space" : "Edit Space").font(.system(size: 20, weight: .semibold))
                    if let movingProject {
                        Text("Move “\(movingProject)” into this Space.").foregroundStyle(.secondary)
                    }
                }
            }
            WorkspaceFormField(title: "Space name") {
                TextField("e.g. Studio", text: $name)
                    .textFieldStyle(.plain).focused($nameFocused).workspaceControl(focused: nameFocused, height: 42)
                    .onSubmit(save).accessibilityLabel("Space name")
                if trimmedName.count > 40 {
                    Text("Use 40 characters or fewer.").font(.caption).foregroundStyle(Theme.attention)
                }
            }
            Button {
                showsAppearance.toggle()
            } label: {
                Label(showsAppearance ? "Hide appearance" : "Choose icon and color",
                      systemImage: showsAppearance ? "chevron.down" : "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.action)
                    .frame(minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(SpaceContentMarker(name: "space-appearance"))
            if showsAppearance { appearanceOptions }
            if saveFailed {
                Text("Couldn’t save this Space. Close the sheet and try again.")
                    .foregroundStyle(Theme.attention)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(WorkspaceButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button(isCreating ? "Create Space" : "Save") { save() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).disabled(!validName)
                    #if DEBUG
                        .background(DebugViewMarker(name: "space-editor-save"))
                    #endif
            }
        }.padding(26).frame(width: 440).background(Theme.canvas)
            .defaultFocus($nameFocused, true)
            .onAppear { nameFocused = true }
        #if DEBUG
            .background(DebugViewMarker(name: "space-editor"))
        #endif
    }

    private var appearanceOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Icon").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(ProjectSpace.symbols, id: \.self) { choice in
                        Button { symbol = choice } label: {
                            Image(systemName: choice).font(.system(size: 15)).frame(width: 38, height: 38)
                                .foregroundStyle(symbol == choice ? color.tint : .secondary)
                                .background(symbol == choice ? color.tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
                                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(symbol == choice ? color.tint.opacity(0.4) : Theme.hairline) }
                        }.buttonStyle(.plain).accessibilityLabel("Space icon " + choice)
                            .accessibilityAddTraits(symbol == choice ? [.isSelected] : [])
                    }
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("Color").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    ForEach(ProjectSpaceColor.allCases, id: \.self) { choice in
                        Button { color = choice } label: {
                            Circle().fill(choice.tint).frame(width: 23, height: 23)
                                .padding(4).overlay { Circle().strokeBorder(color == choice ? choice.tint : .clear, lineWidth: 1.5) }
                        }.buttonStyle(.plain).help(choice.rawValue.capitalized)
                            .accessibilityLabel(choice.rawValue.capitalized)
                            .accessibilityAddTraits(color == choice ? [.isSelected] : [])
                        #if DEBUG
                            .background(DebugViewMarker(name: "space-color-" + choice.rawValue))
                        #endif
                    }
                }
            }
        }
    }

    private func save() {
        guard validName, model.spaceEditor?.id == request.id else { return }
        saveFailed = !model.saveSpace(request, name: trimmedName, color: color, symbol: symbol)
    }
}

struct SpaceEmptyView: View {
    @Environment(AppModel.self) private var model

    private var otherSpacesWithProjects: [ProjectSpace] {
        model.workspace.spaces.filter { $0.id != model.selectedSpace.id && !model.workspace.projects(in: $0.id).isEmpty }
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: model.selectedSpace.symbol).font(.system(size: 34, weight: .light))
                .foregroundStyle(model.selectedSpace.color.tint).frame(width: 80, height: 80)
                .background(model.selectedSpace.color.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 22))
            VStack(spacing: 8) {
                Text(model.selectedSpace.name).font(.system(size: 25, weight: .semibold))
                Text("Open a project folder or start with a note or ticket.")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button { model.chooseProject() } label: { Label("Open Project", systemImage: "folder.badge.plus") }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                if !otherSpacesWithProjects.isEmpty {
                    Menu("Move Existing Project") {
                        ForEach(otherSpacesWithProjects) { space in
                            Menu(space.name) {
                                ForEach(model.workspace.projects(in: space.id)) { project in
                                    Button(project.name) {
                                        if model.moveProject(project.id, toSpace: model.selectedSpace.id) { model.openProject(project) }
                                    }
                                }
                            }
                        }
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .workspaceControl(height: 36)
                }
            }.controlSize(.large).fixedSize(horizontal: true, vertical: false).padding(.top, 4)
            HStack(spacing: 8) {
                Button { model.openSpaceSection(.notes) } label: { Label("Notes", systemImage: "doc.text") }
                    .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                Button { model.openSpaceSection(.tickets) } label: { Label("Tickets", systemImage: "checklist") }
                    .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
        #if DEBUG
            .background(DebugViewMarker(name: "space-empty"))
        #endif
    }
}
