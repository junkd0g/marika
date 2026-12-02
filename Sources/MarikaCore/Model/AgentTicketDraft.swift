import CryptoKit
import Foundation

public struct AgentTicketSource: Codable, Hashable, Sendable {
    public let sessionID: UUID
    public let messageID: String
    private let draftFingerprint: String

    public init(sessionID: UUID, messageID: String, draft: AgentTicketDraft) {
        self.sessionID = sessionID
        self.messageID = messageID
        let fields = [draft.title, draft.body, draft.status.rawValue, draft.priority.rawValue, draft.kind.rawValue]
        let identity = fields.map { "\($0.utf8.count):\($0)" }.joined()
        self.draftFingerprint = Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }
}

public struct AgentTicketDraft: Sendable {
    public let title: String
    public let body: String
    public let status: SpaceTicket.Status
    public let priority: SpaceTicket.Priority
    public let kind: SpaceTicket.Kind

    public init(arguments: JSONValue) throws {
        title = (arguments["title"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        body = try Self.string("body", in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty, title.count <= 200, title.rangeOfCharacter(from: .newlines) == nil else {
            throw TicketWorkError("Provide a single-line ticket title of 1 to 200 characters.")
        }
        guard body.utf8.count <= 64_000 else { throw TicketWorkError("Keep the ticket description under 64 KB.") }
        status = try Self.option("status", in: arguments, default: .todo)
        priority = try Self.option("priority", in: arguments, default: .medium)
        kind = try Self.option("kind", in: arguments, default: .task)
    }

    private static func string(_ key: String, in arguments: JSONValue) throws -> String? {
        guard let value = arguments[key] else { return nil }
        guard let text = value.string else { throw TicketWorkError("Provide ticket \(key) as text.") }
        return text
    }

    private static func option<Value: CaseIterable & RawRepresentable>(
        _ key: String, in arguments: JSONValue, default fallback: Value
    ) throws -> Value where Value.RawValue == String {
        guard let text = try string(key, in: arguments)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return fallback }
        guard let result = Value.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame }) else {
            throw TicketWorkError("Choose a ticket \(key) from \(Value.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return result
    }
}

extension Workspace {
    public func existingTicket(from source: AgentTicketSource) -> SpaceTicket? {
        spaces.lazy.flatMap(\.tickets).first { $0.agentSource == source }
    }

    public mutating func createTicket(from draft: AgentTicketDraft, projectID: UUID, source: AgentTicketSource) throws -> SpaceTicket {
        guard let spaceID = projects.first(where: { $0.id == projectID })?.spaceID,
              let ticket = createTicket(in: spaceID, status: draft.status) else {
            throw TicketWorkError("This project's space is no longer available.")
        }
        var created = ticket
        updateTicket(ticket.id, in: spaceID) {
            $0.title = draft.title
            $0.body = draft.body
            $0.kind = draft.kind
            $0.priority = draft.priority
            $0.projectID = projectID
            $0.agentSource = source
            created = $0
        }
        return created
    }
}
