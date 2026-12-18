import AppKit
import MarikaCore
import SwiftUI

struct ComposerContextPreview: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: SessionController
    let isMention: Bool
    @State private var showsHandoff = true
    @State private var error: String?
    @State private var adding = false

    private var project: Project? { model.project(for: session.meta) }
    private var pins: [SpaceFilePin] { model.contextPins(for: session.meta) }
    private var availablePins: [SpaceFilePin] {
        let attached = Set(session.draftFiles.compactMap(\.pinID))
        return pins.filter { !attached.contains($0.id) }
    }
    private var excluded: Set<ProviderHandoff.Entry.ID> { session.meta.excludedHandoffEntries ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Context for next message").font(.headline)
                if isMention {
                    Text("Files go with the message to the mentioned agent.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Sending to \(session.meta.agent.shortName)").font(.caption).foregroundStyle(.secondary)
                }
                if let queued = session.meta.queuedAgent {
                    Text("\(queued.shortName) takes over after this turn.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details.padding(.trailing, 4) }
            }
            .frame(maxHeight: 360)
            if let error { Text(error).font(.caption).foregroundStyle(Theme.attention).textSelection(.enabled) }
            Text("These controls apply to context Marika adds to this message.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 405)
        .background(Theme.panel)
        #if DEBUG
            .background(DebugViewMarker(name: "composer-context-preview"))
        #endif
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 15) {
            if session.meta.needsProviderContext == true && !isMention { handoff }
            files
            if let usage = session.context {
                LabeledContent("Reported context") {
                    Text(Format.tokens(usage.usedTokens) + " / " + Format.tokens(usage.maxTokens) + " tokens")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var handoff: some View {
        let entries = session.handoffEntries
        let count = entries.count { !excluded.contains($0.id) }
        return DisclosureGroup(isExpanded: $showsHandoff) {
            VStack(alignment: .leading, spacing: 10) {
                if entries.isEmpty {
                    Text("No visible messages or tool results to transfer.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in handoffRow(entry) }
            }
            .padding(.top, 8)
        } label: {
            Text("Provider handoff · \(count) of \(entries.count) included").font(.subheadline.weight(.semibold))
        }
        #if DEBUG
            .background(DebugViewMarker(name: "composer-context-handoff"))
        #endif
    }

    private func handoffRow(_ entry: ProviderHandoff.Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { !excluded.contains(entry.id) }, set: {
                session.includeHandoffEntry(entry.id, included: $0)
            })) {
                Text(handoffLabel(entry)).font(.caption.weight(.medium))
            }
            .toggleStyle(.checkbox)
            #if DEBUG
                .background(DebugViewMarker(name: "composer-context-entry-" + entry.kind.rawValue))
            #endif
            DisclosureGroup {
                Text(entry.text).font(.caption).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            } label: {
                Text(entry.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(.leading, 18)
        }
    }

    private func handoffLabel(_ entry: ProviderHandoff.Entry) -> String {
        let label = switch entry.kind {
        case .task: "Original task"
        case .user: "Your message"
        case .assistant: "Agent reply"
        case .tool: "Tool result"
        }
        return label + (entry.truncated ? " · excerpt" : "")
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Files for this message").font(.subheadline.weight(.semibold))
                Spacer()
                if adding { ProgressView().controlSize(.small) }
                Button("Attach saved file…", action: chooseFile)
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                    .disabled(adding || project?.runtime != nil || project == nil)
            }
            if session.draftFiles.isEmpty {
                Text("Choose a saved file or add a pin from this Space.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach($session.draftFiles) { $file in
                fileRow($file)
            }
            if !session.draftImages.isEmpty {
                Label(session.draftImages.count == 1 ? "1 attached image" : "\(session.draftImages.count) attached images", systemImage: "photo")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !availablePins.isEmpty {
                Text("Pinned in this Space").font(.caption.weight(.medium)).padding(.top, 3)
                ForEach(availablePins) { pinRow($0) }
            }
        }
    }

    private func fileRow(_ file: Binding<MessageContextFile>) -> some View {
        let reference = file.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(isOn: file.included) {
                    Text(reference.path).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                }
                .toggleStyle(.checkbox)
                #if DEBUG
                    .background(DebugViewMarker(name: "composer-context-file"))
                #endif
                Spacer()
                if canPin(reference) {
                    Button("Pin to Space") { pin(reference) }.buttonStyle(.borderless)
                }
                Button {
                    session.draftFiles.removeAll { $0.id == reference.id }
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(reference.path)")
            }
            DisclosureGroup {
                if !reference.note.isEmpty {
                    Text(reference.note).font(.caption).textSelection(.enabled).padding(.vertical, 4)
                }
                Text(reference.text).font(Theme.codeSmall).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(reference.project + (reference.truncated ? " · first 16 KB" : " · saved excerpt"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.leading, 18)
        }
    }

    private func pinRow(_ pin: SpaceFilePin) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pin.path).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(pin.note.isEmpty ? model.project(id: pin.projectID)?.name ?? "" : pin.note)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Add") { add { try await model.addContextPin(pin, to: session) } }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
                .disabled(adding)
                #if DEBUG
                    .background(DebugViewMarker(name: "composer-context-pin"))
                #endif
        }
    }

    private func chooseFile() {
        guard let project else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = session.meta.agentTask?.workspace.map { URL(fileURLWithPath: $0.workingPath) } ?? project.editorURL
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Attach"
        panel.begin { response in
            if response == .OK, let url = panel.url { add { try await model.addSavedFileContext(url, to: session) } }
        }
    }

    private func canPin(_ file: MessageContextFile) -> Bool {
        guard let source = model.project(id: file.projectID), source.spaceID != nil,
              source.repositoryURLs.contains(where: { $0.path == file.rootPath }) else { return false }
        return !pins.contains { pin in
            pin.projectID == file.projectID && pin.path == file.path && (pin.repositoryPath ?? source.path) == file.rootPath
        }
    }

    private func pin(_ file: MessageContextFile) {
        error = nil
        do { try model.pinFile(file.path, root: URL(fileURLWithPath: file.rootPath), projectID: file.projectID) }
        catch { self.error = error.localizedDescription }
    }

    private func add(_ action: @escaping @MainActor () async throws -> Void) {
        error = nil
        adding = true
        Task {
            defer { adding = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}
