import MarikaCore
import SwiftUI

enum ComposerContextSelection: Hashable {
    case file(UUID)
    case image(String)
    case pins
}

struct ComposerContextPreview: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: SessionController
    @Binding var selection: ComposerContextSelection?
    let recipient: String
    let holdsAttachments: Bool
    let adding: Bool
    let error: String?
    let addPin: (SpaceFilePin) -> Void
    let close: () -> Void

    @State private var pinError: String?

    private var pins: [SpaceFilePin] { model.contextPins(for: session.meta) }
    private var availablePins: [SpaceFilePin] {
        let attached = Set(session.draftFiles.compactMap(\.pinID))
        return pins.filter { !attached.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ComposerContextHeading(title: "This message", subtitle: recipient, close: close)
            if holdsAttachments {
                Text("Attachments stay in your draft while you reply to the approval.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollViewReader { proxy in
                ViewThatFits(in: .vertical) {
                    details.fixedSize(horizontal: false, vertical: true)
                    ScrollView { details.padding(.trailing, 4) }
                }
                .frame(maxHeight: 360)
                .onChange(of: selection, initial: true) { _, value in
                    if let value { proxy.scrollTo(value, anchor: .top) }
                }
            }
            if adding { ProgressView("Adding attachment…").controlSize(.small) }
            if let message = pinError ?? error {
                Text(message).font(.caption).foregroundStyle(Theme.attention).textSelection(.enabled)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(Theme.panel)
        .onExitCommand(perform: close)
        #if DEBUG
        .background(DebugViewMarker(name: "composer-context-preview"))
        #endif
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            let included = session.draftFiles.filter(\.included)
            let excluded = session.draftFiles.filter { !$0.included }
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle(holdsAttachments ? "Attachments in draft" : "Included in this message")
                if included.isEmpty && session.draftImages.isEmpty {
                    Text("Use + to add a file or image.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(included) { fileRow($0) }
                ForEach(session.draftImages) { imageRow($0) }
            }
            if !excluded.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("Excluded from this message")
                    ForEach(excluded) { fileRow($0) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Pinned in this Space")
                if availablePins.isEmpty {
                    Text(pins.isEmpty ? "Pin files from Code to reuse them here." : "All pinned files are in this draft.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(availablePins) { pinRow($0) }
            }
            .id(ComposerContextSelection.pins)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func fileRow(_ file: MessageContextFile) -> some View {
        let target = ComposerContextSelection.file(file.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                rowLabel(file.path, subtitle: file.project + (file.truncated ? " · first 16 KB" : " · saved excerpt"), icon: "doc")
                Spacer(minLength: 0)
                if !file.included {
                    Button("Include") { setIncluded(file, true) }.buttonStyle(.borderless)
                }
                previewButton(target, name: file.path)
                Button {
                    session.draftFiles.removeAll { $0.id == file.id }
                    if selection == target { selection = nil }
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(file.path)")
            }
            .contextMenu {
                if file.included {
                    Button("Exclude from this message") { setIncluded(file, false) }
                }
                if canPin(file) { Button("Pin to Space") { pin(file) } }
            }
            if selection == target {
                VStack(alignment: .leading, spacing: 6) {
                    if !file.note.isEmpty { Text(file.note).font(.caption).textSelection(.enabled) }
                    Text(file.text).font(Theme.codeSmall).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(cornerRadius: 7)
            }
        }
        .id(target)
        #if DEBUG
        .background(DebugViewMarker(name: "composer-context-file"))
        #endif
    }

    private func imageRow(_ image: ImageAttachment) -> some View {
        let target = ComposerContextSelection.image(image.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                rowLabel(image.displayName, subtitle: "Image", icon: "photo")
                Spacer(minLength: 0)
                previewButton(target, name: image.displayName)
                Button {
                    session.draftImages.removeAll { $0.id == image.id }
                    if selection == target { selection = nil }
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(image.displayName)")
            }
            if selection == target {
                AttachmentThumbnail(attachment: image, size: 220, fit: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(image.displayName)
            }
        }
        .id(target)
    }

    private func previewButton(_ target: ComposerContextSelection, name: String) -> some View {
        Button(selection == target ? "Hide" : "Preview") {
            selection = selection == target ? nil : target
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(selection == target ? "Hide \(name)" : "Preview \(name)")
    }

    private func rowLabel(_ title: String, subtitle: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .help(title)
    }

    private func pinRow(_ pin: SpaceFilePin) -> some View {
        HStack(spacing: 8) {
            rowLabel(pin.path, subtitle: model.project(id: pin.projectID)?.name ?? "", icon: "pin")
                .help(pin.note.isEmpty ? pin.path : pin.note)
            Spacer(minLength: 0)
            Button("Add to message") { pinError = nil; addPin(pin) }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
                .disabled(adding)
                #if DEBUG
                .background(DebugViewMarker(name: "composer-context-pin"))
                #endif
        }
    }

    private func setIncluded(_ file: MessageContextFile, _ included: Bool) {
        guard let index = session.draftFiles.firstIndex(where: { $0.id == file.id }) else { return }
        session.draftFiles[index].included = included
    }

    private func canPin(_ file: MessageContextFile) -> Bool {
        guard let source = model.project(id: file.projectID), source.spaceID != nil,
              source.repositoryURLs.contains(where: { $0.path == file.rootPath }) else { return false }
        return !pins.contains { pin in
            pin.projectID == file.projectID && pin.path == file.path && (pin.repositoryPath ?? source.path) == file.rootPath
        }
    }

    private func pin(_ file: MessageContextFile) {
        pinError = nil
        do { try model.pinFile(file.path, root: URL(fileURLWithPath: file.rootPath), projectID: file.projectID) }
        catch { pinError = error.localizedDescription }
    }
}

struct ComposerHandoffPreview: View {
    let session: SessionController
    let close: () -> Void

    var body: some View {
        let entries = session.handoffEntries
        let excluded = session.meta.excludedHandoffEntries ?? []
        VStack(alignment: .leading, spacing: 12) {
            ComposerContextHeading(title: "History to carry over", subtitle: "Sending to \(session.meta.agent.shortName)", close: close)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(isOn: Binding(get: { !excluded.contains(entry.id) }, set: {
                                session.includeHandoffEntry(entry.id, included: $0)
                            })) {
                                Text(label(entry)).font(.caption.weight(.medium))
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
                }
            }
            .frame(idealHeight: min(340, CGFloat(entries.count) * 59), maxHeight: 340)
        }
        .padding(16).frame(width: 360)
        .background(Theme.panel)
        .onExitCommand(perform: close)
        #if DEBUG
        .background(DebugViewMarker(name: "composer-context-handoff"))
        #endif
    }

    private func label(_ entry: ProviderHandoff.Entry) -> String {
        let title = switch entry.kind {
        case .task: "Original task"
        case .user: "Your message"
        case .assistant: "Agent reply"
        case .tool: "Tool result"
        }
        return title + (entry.truncated ? " · excerpt" : "")
    }
}

private struct ComposerContextHeading: View {
    let title: String
    let subtitle: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(action: close) { Image(systemName: "xmark").padding(4) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close")
        }
    }
}

struct ConversationContextUsage: View {
    let usage: ContextUsage

    var body: some View {
        let fraction = max(0, usage.fraction)
        let percent = Int((fraction * 100).rounded())
        HStack(spacing: 5) {
            Capsule().fill(Theme.hairline).overlay(alignment: .leading) {
                Capsule().fill(fraction > 0.85 ? .red : fraction > 0.65 ? Theme.attention : Theme.action)
                    .frame(width: 28 * fraction)
            }
            .frame(width: 28, height: 4)
            Text("\(percent)% used").monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityLabel("\(percent)% of the conversation context window used")
        .help("Last reported by the provider: \(Format.tokens(usage.usedTokens)) of \(Format.tokens(usage.maxTokens)) tokens")
    }
}
