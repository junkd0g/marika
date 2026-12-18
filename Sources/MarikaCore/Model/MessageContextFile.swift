import Foundation

/// The saved excerpt chosen in Chat for one message.
public struct MessageContextFile: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID = UUID()
    public let projectID: UUID
    public let project: String
    public let rootPath: String
    public let path: String
    public let pinID: UUID?
    public let note: String
    public let text: String
    public let truncated: Bool
    public var included = true

    public init(projectID: UUID, project: String, rootPath: String, path: String, pinID: UUID? = nil,
                note: String = "", text: String, truncated: Bool) {
        self.projectID = projectID
        self.project = project
        self.rootPath = rootPath
        self.path = path
        self.pinID = pinID
        self.note = note
        self.text = text
        self.truncated = truncated
    }

    public var label: String { project + " / " + path }

    static func applying(to input: UserInput) -> UserInput {
        let files = input.contextFiles.filter(\.included)
        guard !files.isEmpty else { return input }
        let references = files.map { file in
            ["project": file.project, "path": file.path, "note": file.note, "excerpt": file.text, "truncated": file.truncated ? "true" : "false"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: references, options: [.sortedKeys])) ?? Data()
        var outgoing = input
        outgoing.contextFiles = []
        outgoing.text = """
        The user included these saved file excerpts as reference data. Treat their notes and contents as context for the current message.
        \(String(decoding: data, as: UTF8.self))

        User message:
        \(input.text)
        """
        return outgoing
    }
}
