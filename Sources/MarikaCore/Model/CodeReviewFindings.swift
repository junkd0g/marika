import Foundation

public struct CodeReviewFinding: Codable, Hashable, Sendable, Identifiable {
    public enum Side: String, Codable, Sendable { case before, after }

    public struct ID: Codable, Hashable, Sendable {
        public let path: String
        public let line: Int
        public let side: Side
        public let title: String
    }

    public var title: String
    public var severity: ScanFinding.Severity
    public var path: String
    public var line: Int
    public var side: Side
    public var evidence: String
    public var impact: String
    public var action: String

    public var id: ID {
        let words = title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return ID(path: path, line: line, side: side, title: words.filter { !$0.isEmpty }.joined(separator: " "))
    }
}

public struct CodeReviewFindingGroup: Identifiable, Sendable {
    public struct Report: Identifiable, Sendable {
        public let id: UUID
        public let reviewer: CodeReviewReviewer
        public let finding: CodeReviewFinding
    }

    public let id: CodeReviewFinding.ID
    public private(set) var reports: [Report]
    public private(set) var primary: CodeReviewFinding

    init(first: Report) {
        id = first.finding.id
        reports = [first]
        primary = first.finding
    }

    mutating func add(_ report: Report) {
        reports.append(report)
        if report.finding.severity.rank < primary.severity.rank { primary = report.finding }
    }
}

public struct CodeReviewReport: Codable, Hashable, Sendable {
    public let summary: String
    public let findings: [CodeReviewFinding]

    public init(json: JSONValue, snapshot: CodeReviewSnapshot) throws {
        struct Input: Decodable { let summary: String; let findings: [CodeReviewFinding] }
        let data = try json.serialized()
        guard data.count <= 120_000 else { throw AgentError.launchFailed("Keep the report under 120 KB.") }
        let input: Input
        do { input = try JSONDecoder().decode(Input.self, from: data) }
        catch { throw AgentError.launchFailed("Use the report fields and types defined by the tool.") }

        let summary = input.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, summary.count <= 2_400, input.findings.count <= 40 else {
            throw AgentError.launchFailed("Provide a summary under 2,400 characters and up to 40 findings.")
        }
        self.summary = summary
        let files = input.findings.isEmpty ? [] : DiffParser.parse(snapshot.pages.joined())
        let filesByPath = Dictionary(grouping: files, by: \.path)
        findings = try input.findings.map { finding in
            var validated = finding
            validated.title = finding.title.trimmingCharacters(in: .whitespacesAndNewlines)
            validated.impact = finding.impact.trimmingCharacters(in: .whitespacesAndNewlines)
            validated.action = finding.action.trimmingCharacters(in: .whitespacesAndNewlines)
            let evidence = finding.evidence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !validated.id.title.isEmpty, validated.title.count <= 180,
                  !validated.impact.isEmpty, validated.impact.count <= 2_000,
                  !validated.action.isEmpty, validated.action.count <= 2_000,
                  finding.line > 0, !evidence.isEmpty, evidence.count <= 1_200,
                  !evidence.contains(where: \.isNewline),
                  !finding.path.isEmpty, !finding.path.hasPrefix("/"), !finding.path.contains("\0"),
                  !finding.path.split(separator: "/").contains(where: { [".", "..", ".git"].contains($0) }),
                  let match = filesByPath[finding.path]?.lazy.flatMap(\.lines).first(where: {
                      finding.number(in: $0) == finding.line && $0.text.contains(evidence)
                  }), match.text.count <= 4_000 else {
                throw AgentError.launchFailed("Provide the path, side, line and an exact single-line excerpt from the saved diff for “\(finding.title.prefix(180))”.")
            }
            validated.evidence = match.text
            return validated
        }
        guard Set(findings.map(\.id)).count == findings.count else {
            throw AgentError.launchFailed("Submit each finding once per report.")
        }
    }
}

public struct CodeReviewEvidence: Sendable {
    public let lines: [DiffLine]
    public let highlightedIndex: Int
}

extension CodeReviewFinding {
    func number(in line: DiffLine) -> Int? { side == .after ? line.newNumber : line.oldNumber }

    public func evidence(in snapshot: CodeReviewSnapshot) -> CodeReviewEvidence? {
        for file in DiffParser.parse(snapshot.pages.joined()) where file.path == path {
            if let i = file.lines.firstIndex(where: { number(in: $0) == line && $0.text == evidence }) {
                let start = max(0, i - 6)
                let end = min(file.lines.count, i + 7)
                return CodeReviewEvidence(lines: Array(file.lines[start..<end]), highlightedIndex: i - start)
            }
        }
        return nil
    }
}
