import Foundation
import UniformTypeIdentifiers

public struct TicketMedia: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case image, video, audio }

    public let id: UUID
    public let name: String
    public let kind: Kind
    public let byteCount: Int64

    fileprivate var storedFileName: String {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return id.uuidString
        }
        return id.uuidString + "." + ext
    }
}

/// Keeps the media itself out of workspace.json so large recordings are copied without decoding them.
public actor TicketMediaStorage {
    public static let supportedTypes: [UTType] = [.image, .movie, .audio]
    private let directory: URL

    init(directory: URL) { self.directory = directory }

    public func copy(from url: URL) throws -> TicketMedia {
        guard url.isFileURL else { throw TicketWorkError("Choose a local image, video, or audio file.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let source = url.resolvingSymlinksInPath()
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0,
              let type = UTType(filenameExtension: source.pathExtension) else {
            throw TicketWorkError("Choose a nonempty image, video, or audio file.")
        }
        let kind: TicketMedia.Kind
        if type.conforms(to: .image) { kind = .image }
        else if type.conforms(to: .movie) { kind = .video }
        else if type.conforms(to: .audio) { kind = .audio }
        else { throw TicketWorkError("Choose an image, video, or audio file.") }

        let media = TicketMedia(id: UUID(), name: source.lastPathComponent, kind: kind, byteCount: Int64(size))
        try write(media) { try FileManager.default.copyItem(at: source, to: $0) }
        return media
    }

    public func saveScreenshot(_ png: Data) throws -> TicketMedia {
        guard !png.isEmpty else { throw TicketWorkError("The clipboard image is empty.") }
        let media = TicketMedia(id: UUID(), name: "Screenshot.png", kind: .image, byteCount: Int64(png.count))
        try write(media) { try png.write(to: $0, options: .atomic) }
        return media
    }

    public nonisolated func fileURL(for media: TicketMedia) -> URL {
        directory.appendingPathComponent(media.storedFileName, isDirectory: false)
    }

    public nonisolated func preview(for media: TicketMedia) -> FilePreviewSnapshot {
        let url = fileURL(for: media)
        return FilePreviewSnapshot(url: url, typeName: UTType(filenameExtension: url.pathExtension)?.localizedDescription
                                   ?? media.kind.rawValue, byteCount: media.byteCount, modifiedAt: nil)
    }

    /// Only for a newly copied file that was never linked from a ticket or a backup.
    public func discardPending(_ media: TicketMedia) {
        try? FileManager.default.removeItem(at: fileURL(for: media))
    }

    private func write(_ media: TicketMedia, copy: (URL) throws -> Void) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = fileURL(for: media)
        do {
            try copy(url)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? files.removeItem(at: url)
            throw error
        }
    }
}
