import MarikaCore
import SwiftUI

struct SpacePinnedContextButton: View {
    @Environment(AppModel.self) private var model
    let space: ProjectSpace
    let compact: Bool
    @State private var isPresented = false
    @State private var editingNote: UUID?
    @State private var note = ""
    @State private var error: String?
    @State private var isAddingToChat = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 9) {
                Image(systemName: "pin").frame(width: 16)
                Text("Pinned Context")
                Spacer(minLength: 0)
                if !space.pinnedFiles.isEmpty {
                    Text(space.pinnedFiles.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 13.5)).foregroundStyle(Theme.ink)
            .padding(.horizontal, 10).padding(.vertical, compact ? 4 : 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .trailing) { content }
        .onChange(of: isPresented) { _, presented in
            if !presented { error = nil; editingNote = nil }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pinned Context").font(.headline)
            if space.pinnedFiles.isEmpty {
                Text("Right-click a file in Code and choose Pin to Space.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(space.pinnedFiles) { pin in
                            fileRow(pin)
                            Divider()
                        }
                    }
                }
                .frame(idealHeight: min(320, 58 * CGFloat(space.pinnedFiles.count) + (editingNote == nil ? 0 : 35)), maxHeight: 320)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.attention) }
        }
        .padding(14).frame(width: 340)
    }

    private func fileRow(_ pin: SpaceFilePin) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Button {
                    do { try model.openPinnedFile(pin); isPresented = false }
                    catch { self.error = error.localizedDescription }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(pin.path, systemImage: FileVisuals.symbol(pin.path))
                            .font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text(model.project(id: pin.projectID)?.name ?? "Unavailable project")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .help(pin.path)
                Spacer(minLength: 6)
                Menu {
                    Button("Use in This Chat", systemImage: "text.bubble") { addToChat(pin) }
                        .disabled(model.selectedSessionID == nil || isAddingToChat)
                    Button("Edit Note", systemImage: "pencil") { editingNote = pin.id; note = pin.note }
                    Button("Unpin File", systemImage: "pin.slash") {
                        model.removePin(pin.id, from: space.id)
                        if editingNote == pin.id { editingNote = nil }
                    }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Options for \(pin.path)")
            }
            if editingNote == pin.id {
                HStack {
                    TextField("When to use this file", text: $note).onSubmit { saveNote(pin) }
                    Button("Save") { saveNote(pin) }
                }
            } else if !pin.note.isEmpty {
                Text(pin.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 6)
    }

    private func addToChat(_ pin: SpaceFilePin) {
        error = nil
        isAddingToChat = true
        Task {
            defer { isAddingToChat = false }
            do { try await model.usePinnedFileInChat(pin); isPresented = false }
            catch { self.error = error.localizedDescription }
        }
    }

    private func saveNote(_ pin: SpaceFilePin) {
        model.updatePinNote(pin.id, in: space.id, note: note)
        editingNote = nil
    }
}
