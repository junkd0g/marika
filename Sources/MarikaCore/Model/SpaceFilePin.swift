import Foundation

/// A saved reference to a file in a local project checkout.
public struct SpaceFilePin: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public let projectID: UUID
    public let path: String
    public let repositoryPath: String?
    public var note: String

    public init(projectID: UUID, path: String, repositoryPath: String? = nil, note: String = "") {
        self.projectID = projectID
        self.path = path
        self.repositoryPath = repositoryPath
        self.note = note
    }

    public func file(in root: URL) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }), !path.contains("\0") else {
            throw AgentError.launchFailed("The pinned path must be inside its project.")
        }
        let base = FilePath.resolved(root.standardizedFileURL.path)
        let target = URL(fileURLWithPath: FilePath.resolved(root.appendingPathComponent(path).path))
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard target.path.hasPrefix(prefix),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw AgentError.launchFailed("The pinned file is unavailable in this checkout.")
        }
        return target
    }

    public func excerpt(in root: URL) throws -> (text: String, truncated: Bool) {
        let limit = 16_384
        let handle = try FileHandle(forReadingFrom: file(in: root))
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        let truncated = data.count > limit
        var sample = data.prefix(limit)
        guard !sample.contains(0) else { throw AgentError.launchFailed("Pinned context supports UTF-8 text files.") }
        // Drop a partial UTF-8 scalar at the excerpt boundary.
        if truncated {
            for _ in 0..<3 where String(data: sample, encoding: .utf8) == nil { sample = sample.dropLast() }
        }
        guard let text = String(data: sample, encoding: .utf8) else {
            throw AgentError.launchFailed("Pinned context supports UTF-8 text files.")
        }
        return (text, truncated)
    }
}
