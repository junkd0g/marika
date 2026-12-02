import AppKit
import MarikaCore
import SwiftUI
import UniformTypeIdentifiers

struct TicketMediaSection: View {
    @Environment(AppModel.self) private var model
    let ticketID: UUID
    let media: [TicketMedia]
    @State private var isTargeted = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var preview: TicketMedia?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Media").font(.system(size: 12, weight: .semibold))
                Spacer()
                if isImporting { ProgressView().controlSize(.small).accessibilityLabel("Attaching media") }
                Menu("Add Media", systemImage: "paperclip") {
                    Button("Choose Files…", systemImage: "folder", action: chooseFiles)
                    Button("Paste Image", systemImage: "clipboard", action: pasteImage)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(isImporting)
                .background(SpaceContentMarker(name: "ticket-media-add"))
            }
            if media.isEmpty {
                Text("Drop images, videos, or audio here")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(media) { attachment in tile(attachment) }
                    }
                }
                .frame(height: 40)
            }
            if let importError {
                Text(importError).font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(10)
        .background(isTargeted ? Theme.action.opacity(0.12) : Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(isTargeted ? Theme.action : Theme.hairline) }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: dropFiles)
        .sheet(item: $preview) { attachment in
            TicketMediaPreview(name: attachment.name, snapshot: model.store.ticketMedia.preview(for: attachment))
        }
    }

    private func tile(_ attachment: TicketMedia) -> some View {
        let file = model.store.ticketMedia.fileURL(for: attachment)
        return Button { preview = attachment } label: {
            HStack(spacing: 7) {
                if attachment.kind == .image {
                    AttachmentThumbnail(attachment: ImageAttachment(path: file.path, mediaType: ""), size: 30)
                } else {
                    Image(systemName: attachment.kind == .video ? "play.rectangle" : "waveform")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.action)
                        .frame(width: 30, height: 30)
                }
                Text(attachment.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 5)
            .padding(.trailing, 23)
            .frame(width: 150, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8))
        .help("Preview \(attachment.name)")
        .background(SpaceContentMarker(name: "ticket-media-preview-" + attachment.id.uuidString))
        .overlay(alignment: .trailing) {
            Button {
                model.removeTicketMedia(attachment.id, from: ticketID)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove from ticket")
            .accessibilityLabel("Remove \(attachment.name) from ticket")
            .background(SpaceContentMarker(name: "ticket-media-remove-" + attachment.id.uuidString))
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = TicketMediaStorage.supportedTypes
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let storage = model.store.ticketMedia
        importMedia(panel.urls.map { url in { try await storage.copy(from: url) } })
    }

    private func pasteImage() {
        guard let png = NSPasteboard.general.pngImage() else {
            importError = "Copy an image to the clipboard, then choose Paste Image."
            return
        }
        let storage = model.store.ticketMedia
        importMedia([{ try await storage.saveScreenshot(png) }])
    }

    private func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !isImporting, !files.isEmpty else { return false }
        let storage = model.store.ticketMedia
        let urls = files.map { provider in
            AsyncThrowingStream<URL, Error> { stream in
                _ = provider.loadObject(ofClass: URL.self) { url, error in
                    if let url {
                        stream.yield(url)
                        stream.finish()
                    } else {
                        stream.finish(throwing: error ?? TicketWorkError("Couldn’t read the dropped file."))
                    }
                }
            }
        }
        importMedia(urls.map { stream in
            {
                var urls = stream.makeAsyncIterator()
                guard let url = try await urls.next() else { throw TicketWorkError("Couldn’t read the dropped file.") }
                return try await storage.copy(from: url)
            }
        })
        return true
    }

    private func importMedia(_ loads: [() async throws -> TicketMedia]) {
        guard !loads.isEmpty, !isImporting else { return }
        isImporting = true
        importError = nil
        Task {
            defer { isImporting = false }
            var failures: [String] = []
            for load in loads {
                do {
                    let attachment = try await load()
                    try await model.attachTicketMedia(attachment, to: ticketID)
                }
                catch { failures.append(error.localizedDescription) }
            }
            if let first = failures.first {
                importError = failures.count == 1 ? first : "\(failures.count) files couldn’t be attached. " + first
            }
        }
    }
}

private struct TicketMediaPreview: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let snapshot: FilePreviewSnapshot

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
                    .background(SpaceContentMarker(name: "ticket-media-preview-done"))
            }.padding(14)
            Divider()
            if FileManager.default.fileExists(atPath: snapshot.url.path) {
                FilePreviewView(snapshot: snapshot)
            } else {
                ContentUnavailableView("Media file unavailable", systemImage: "paperclip",
                                       description: Text("Reattach a copy of the original file to preview it."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 680, height: 440)
        .background(Theme.canvas)
        .background(SpaceContentMarker(name: "ticket-media-preview-sheet"))
    }
}
