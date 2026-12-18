import Foundation

/// Stable IDs also identify favourites and recent destinations in a Space.
public struct WorkspaceTool: Identifiable, Sendable, Equatable {
    public enum Group: String, CaseIterable, Sendable { case plan = "Plan", design = "Design", build = "Build", verify = "Verify", operate = "Operate" }
    public let id: String
    public let group: Group
    public let panel: ProjectPanel?
    public let summary: String
    public let keywords: String
    public var title: String { panel?.title ?? id }

    private init(_ group: Group, _ panel: ProjectPanel, _ summary: String, _ keywords: String = "") {
        self.group = group
        self.panel = panel
        self.id = panel.rawValue
        self.summary = summary
        self.keywords = keywords
    }
    private init(_ group: Group, _ title: String, _ summary: String, _ keywords: String = "") {
        self.group = group
        self.id = title
        self.panel = nil
        self.summary = summary
        self.keywords = keywords
    }

    public static let library: [Self] = [
        .init(.plan, "Tickets", "Track work and send a ticket to the Software Factory.", "issues backlog kanban scope sprint"),
        .init(.plan, "Notes", "Write a plan or turn a checklist into tickets for this Space.", "ideas documents"),
        .init(.plan, .research, "Investigate a technical decision with sources.", "compare models"),
        .init(.plan, "Knowledge", "Find the project decisions your agents can use.", "memory context"),
        .init(.design, .design, "Draw an interface or import an architecture from code.", "canvas diagram wireframe components design system tokens"),
        .init(.build, .conversation, "Ask questions, plan a change or build with an agent.", "conversation ai message"),
        .init(.build, .code, "Find and edit project files.", "editor ide source files"),
        .init(.build, .terminal, "Run commands in the project directory.", "shell console cli"),
        .init(.build, .agents, "Delegate tasks and inspect isolated changes.", "background parallel worktree"),
        .init(.build, .workflows, "Set up a team of agents or automate repeatable work.", "software factory delivery schedule"),
        .init(.build, .browser, "Preview a site and attach feedback to Chat.", "web localhost safari"),
        .init(.build, .iphone, "Build and run an iPhone project.", "ios simulator swift"),
        .init(.verify, .review, "Ask reviewers to check a diff for bugs.", "pull request feedback"),
        .init(.verify, .changes, "Inspect a diff, stage files, commit and push.", "git history branches"),
        .init(.verify, .qa, "Create test cases, replay checks and record evidence.", "tests manual visual regression playwright"),
        .init(.verify, .devices, "Inspect connected devices and simulators.", "ios android mobile"),
        .init(.verify, .stats, "Inspect code health and project statistics.", "metrics scan quality"),
        .init(.operate, .pipelines, "Run supported CI jobs locally and inspect failures.", "github actions logs"),
        .init(.operate, .containers, "Inspect services, workloads, metrics and logs.", "docker kubernetes k8s cluster pods monitoring loki"),
        .init(.operate, .api, "Import an API or send a request.", "api client http rest graphql openapi postman"),
        .init(.operate, .hosting, "Inspect remote pull requests and checks.", "git github gitlab ci pr merge requests")
    ]

    public static func find(_ id: String) -> Self? { library.first { $0.id == id } }

    public func matches(_ query: String) -> Bool {
        let terms = [title, id, summary, keywords, group.rawValue].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { terms.localizedStandardContains(String($0)) }
    }
}

extension ProjectSpace {
    public var pinnedTools: [WorkspaceTool] {
        var seen = Set<String>()
        return (toolPins ?? [ProjectPanel.design.rawValue, ProjectPanel.containers.rawValue, ProjectPanel.api.rawValue])
            .filter { seen.insert($0).inserted }.compactMap(WorkspaceTool.find)
    }
    public mutating func togglePin(_ tool: WorkspaceTool) {
        var ids = toolPins ?? pinnedTools.map(\.id)
        if ids.contains(tool.id) { ids.removeAll { $0 == tool.id } }
        else { ids.append(tool.id) }
        toolPins = ids
    }
    public mutating func recordTool(_ tool: WorkspaceTool) {
        recentTools = [tool.id] + (recentTools ?? []).filter { $0 != tool.id }.prefix(4)
    }
}

public enum TicketStartMode: String, Codable, CaseIterable, Sendable {
    case interactive = "Ask an agent", autonomous = "Run autonomously", factory = "Software Factory"
    public var detail: String {
        switch self {
        case .interactive: "Discuss the ticket with one agent in Chat."
        case .autonomous: "Delegate to one agent and review the result here."
        case .factory: "Scope, implement, review, test and retry with your team."
        }
    }
}

public enum ChatIntent: String, Codable, CaseIterable, Sendable {
    case ask = "Ask", plan = "Plan", build = "Build"
    public var guidance: String {
        switch self {
        case .ask: "Investigate and answer the question. Do not edit files or make changes."
        case .plan: "Research the request and propose a step-by-step implementation and verification plan. Do not make changes yet."
        case .build: "Implement the requested change and verify the result."
        }
    }

    public func applying(to input: UserInput) -> UserInput {
        // Build retains ordinary provider behaviour, including exact slash commands.
        guard self != .build, !input.text.hasPrefix("/") else { return input }
        var message = input
        message.text = guidance + "\n\n" + input.text
        return message
    }
}
