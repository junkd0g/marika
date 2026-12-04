import Foundation

public struct TicketPullRequest: Codable, Equatable, Sendable {
    public let number: Int
    public let url: URL?

    public init(number: Int, url: URL?) {
        self.number = number
        self.url = url
    }
}

public enum TicketLink {
    public static func url(for id: UUID) -> URL { URL(string: "marika://ticket/" + id.uuidString)! }

    public static func ticketID(_ url: URL) -> UUID? {
        guard url.scheme == "marika", url.host == "ticket", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil,
              url.pathComponents.count == 2 else { return nil }
        return UUID(uuidString: url.pathComponents[1])
    }
}

public struct TicketPullRequestText: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(ticket: SpaceTicket, branch: PullRequestBranch, result: TicketWork.Result, evidence: [String] = []) {
        title = String((ticket.key + ": " + ticket.displayTitle).prefix(250))
        let listed = branch.files.prefix(40).map { "- " + Self.code($0) }.joined(separator: "\n")
        let more = branch.files.count > 40 ? "\n- And \(branch.files.count - 40) more files" : ""
        var parts = [
            "## Ticket\n\(ticket.key) · \(Self.code(TicketLink.url(for: ticket.id).absoluteString))",
            "## Reviewed changes\n\(listed)\(more)",
        ]
        if let record = result.verification {
            let status = record.succeeded == true ? "Passed" : record.succeeded == false ? "Failed" : "Incomplete"
            parts.append("## Checks recorded on the ticket\n- \(status) · \(Self.code(record.command)) · \(record.date.ISO8601Format())")
        } else {
            parts.append("## Checks recorded on the ticket\nNo checks recorded.")
        }
        if !evidence.isEmpty {
            parts.append("## Linked verification evidence\n" + evidence.map { "- " + $0 }.joined(separator: "\n"))
        }
        body = parts.joined(separator: "\n\n")
    }

    private static func code(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        let count = line.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: count + 1)
        return fence + " " + line + " " + fence
    }
}
