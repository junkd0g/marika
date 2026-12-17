import Foundation

public struct TicketDeliveryAgent: Codable, Hashable, Sendable {
    public var provider: AgentKind
    public var model: String

    public init(provider: AgentKind = .codex, model: String = "") {
        self.provider = provider; self.model = model
    }
}

public struct TicketDeliveryDefaults: Codable, Hashable, Sendable {
    public var scoper = TicketDeliveryAgent()
    public var implementer = TicketDeliveryAgent()
    public var reviewers = [TicketDeliveryAgent()]
    public var testers = [TicketDeliveryAgent()]
    public var checkCommand = ""
    public var maximumRounds = 3
    public var bypassProviderPrompts = true

    public init() {}

    public func validate() throws {
        guard (1...3).contains(reviewers.count), (1...3).contains(testers.count), (1...5).contains(maximumRounds) else {
            throw TicketWorkError("Choose one to three reviewers, one to three QA agents, and up to five attempts.")
        }
        for agent in [scoper, implementer] + reviewers + testers {
            let model = agent.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AgentKind.availableProviders.contains(agent.provider), !model.isEmpty, model.count <= 200,
                  model.lowercased() != "default", !model.contains(where: \.isNewline) else {
                throw TicketWorkError("Choose a specific model for every role.")
            }
        }
        guard !checkCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, checkCommand.count <= 16_000 else {
            throw TicketWorkError("Set a project test command that exits nonzero when checks fail.")
        }
    }

    func agent(for stage: TicketDeliveryStage) -> TicketDeliveryAgent? {
        switch stage.phase {
        case .scope: scoper
        case .implement, .discuss: implementer
        case .review, .reviewDecision: reviewers.indices.contains(stage.slot) ? reviewers[stage.slot] : nil
        case .qa: testers.indices.contains(stage.slot) ? testers[stage.slot] : nil
        case .check: nil
        }
    }

    func mode(for agent: AgentKind, phase: TicketDeliveryStage.Phase) -> ApprovalMode {
        if bypassProviderPrompts, agent.approvalModes.contains(.bypass) { return .bypass }
        if phase == .qa || phase == .implement { return agent == .gemini ? .acceptEdits : .auto }
        return .plan
    }

    func step(_ phase: TicketDeliveryStage.Phase, round: Int, slot: Int = 0) -> WorkflowStep {
        let stage = TicketDeliveryStage(phase: phase, round: round, slot: slot)
        var step = WorkflowStep(name: stage.title, kind: phase == .check ? .command : .agent,
                                instruction: phase == .check ? checkCommand : stage.instruction)
        step.deliveryStage = stage
        if let agent = agent(for: stage) {
            step.agent = agent.provider
            step.model = agent.model.trimmingCharacters(in: .whitespacesAndNewlines)
            step.mode = mode(for: agent.provider, phase: phase)
        } else if phase == .check { step.recordsSourceCheck = true }
        return step
    }
}

public struct TicketDeliveryStage: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Sendable { case scope, implement, review, discuss, reviewDecision, check, qa }
    public let phase: Phase
    public let round: Int
    public let slot: Int

    public func sharesConversation(with other: Self) -> Bool {
        phase != .check && slot == other.slot && participant == other.participant
    }

    private var participant: Phase {
        switch phase {
        case .discuss: .implement
        case .reviewDecision: .review
        default: phase
        }
    }

    fileprivate var title: String {
        switch phase {
        case .scope: "Explain and scope"
        case .implement: round == 1 ? "Implement" : "Fix remaining issues"
        case .review: "Reviewer \(slot + 1)"
        case .discuss: "Author replies to reviewers"
        case .reviewDecision: "Reviewer \(slot + 1) decision"
        case .check: "Run project checks"
        case .qa: "QA agent \(slot + 1)"
        }
    }

    fileprivate var instruction: String {
        switch phase {
        case .scope:
            "Inspect the project. Explain the problem and its impact, distinguishing observed facts from assumptions. Define what is in and out of scope and write observable acceptance criteria. Do not edit source or ask to leave planning mode."
        case .implement:
            "Implement the recorded scope in the assigned worktree. If this is a repair attempt, address the supplied review and QA issues. Preserve the acceptance criteria and keep the checks meaningful. Report the changes and how you verified them."
        case .review:
            "Independently inspect the implementation against the scope and repository. Identify concrete problems with supporting locations. Report findings for the implementation agent and other reviewers. Do not edit source or ask to leave planning mode."
        case .discuss:
            "Reply to each reviewer from the original implementation chat. Explain which findings are valid, cite source or test evidence for disagreements, and say what you would fix next. Do not modify the candidate during this discussion."
        case .reviewDecision:
            "Read the implementation agent's responses and the other reviews. Address disagreements and give your own final decision based on the current code. Use changesRequested for unresolved actionable findings. Do not edit source or ask to leave planning mode."
        case .qa:
            "Test the scoped behavior in this worktree. Execute the relevant checks or reproduce the acceptance criteria, including failure cases. Report what you actually ran and observed. Use blocked if you cannot exercise the required behavior. Do not change source."
        case .check: "Run project checks."
        }
    }
}

public struct TicketDeliveryScope: Codable, Hashable, Sendable {
    public let problem: String
    public let inScope: [String]
    public let outOfScope: [String]
    public let acceptance: [String]
    public let blocker: String?
}

public struct TicketDeliveryReport: Codable, Hashable, Sendable {
    public enum Verdict: String, Codable, Sendable { case pass, changesRequested, blocked }
    public let verdict: Verdict
    public let summary: String
    public let evidence: [String]
}

public enum TicketDeliverySubmission: Codable, Hashable, Sendable {
    case scope(TicketDeliveryScope)
    case report(TicketDeliveryReport)

    /// A verdict only comes from the current phase's own structured response.
    public static func parse(_ response: String, phase: TicketDeliveryStage.Phase) throws -> Self {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy: .newlines)
        let json = (lines.first == "```json" || lines.first == "```") && lines.last == "```"
            ? lines.dropFirst().dropLast().joined(separator: "\n") : trimmed
        func valid(_ value: String) -> Bool {
            (1...1500).contains(value.count) && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        func valid(_ list: [String]) -> Bool { list.count <= 10 && list.allSatisfy(valid) }
        if json.utf8.count <= 36_000 {
            let decoder = JSONDecoder(), data = Data(json.utf8)
            if phase == .scope, let scope = try? decoder.decode(TicketDeliveryScope.self, from: data),
               valid(scope.problem), valid(scope.inScope), !scope.inScope.isEmpty, valid(scope.outOfScope),
               valid(scope.acceptance), !scope.acceptance.isEmpty, scope.blocker.map(valid) != false {
                return .scope(scope)
            }
            if phase != .scope, phase != .check, let report = try? decoder.decode(TicketDeliveryReport.self, from: data),
               valid(report.summary), valid(report.evidence),
               !report.evidence.isEmpty || (phase != .qa && report.verdict != .changesRequested) || report.verdict == .blocked,
               [.review, .reviewDecision, .qa].contains(phase) || report.verdict != .changesRequested {
                return .report(report)
            }
        }
        throw TicketWorkError("The agent did not return a valid \(phase == .scope ? "scope" : "verdict with evidence"). Retry the step to get a structured result.")
    }

    public var markdown: String {
        func bullets(_ items: [String]) -> String { items.map { "- " + $0 }.joined(separator: "\n") }
        switch self {
        case .scope(let scope):
            let blocker = scope.blocker.map { "\n\n## Blocker\n" + $0 } ?? ""
            return "## Problem\n\(scope.problem)\n\n## In scope\n\(bullets(scope.inScope))\n\n## Out of scope\n\(bullets(scope.outOfScope))\n\n## Acceptance criteria\n\(bullets(scope.acceptance))" + blocker
        case .report(let report):
            let label: String = switch report.verdict {
            case .pass: "Passed"
            case .changesRequested: "Changes requested"
            case .blocked: "Blocked"
            }
            return "**\(label)**\n\n\(report.summary)\n\n\(bullets(report.evidence))"
        }
    }
}

public struct TicketDeliveryProgress: Codable, Hashable, Sendable {
    public let defaults: TicketDeliveryDefaults
    public var round = 1
    public var source: VerificationSnapshot?
    public var blockers: [String] = []
    public init(defaults: TicketDeliveryDefaults) { self.defaults = defaults }
}

extension WorkflowRun {
    public init(delivering defaults: TicketDeliveryDefaults, ticketKey: String, input: String) {
        let definition = AutomationWorkflow(name: "Delivery · " + ticketKey, steps: [defaults.step(.scope, round: 0)])
        self.init(workflow: definition, trigger: "Ticket delivery", input: input)
        delivery = TicketDeliveryProgress(defaults: defaults)
    }

    public var scopedTicket: String? {
        steps.first(where: { $0.step.deliveryStage?.phase == .scope })?.deliverySubmission?.markdown
    }

    public func previousDeliverySession(for index: Int) -> UUID? {
        guard let stage = steps[index].step.deliveryStage else { return nil }
        return steps[..<index].last { earlier in
            earlier.sessionID != nil && earlier.step.deliveryStage.map(stage.sharesConversation(with:)) == true
        }?.sessionID
    }

    /// Called only when the current set of steps has no remaining active work.
    public mutating func advanceDelivery() -> Bool {
        guard var progress = delivery, let phase = steps.last?.step.deliveryStage?.phase, !hasUnhandledFailure else { return false }
        let current = steps.filter { $0.step.deliveryStage?.round == progress.round }
        let defaults = progress.defaults

        func failures(_ phase: TicketDeliveryStage.Phase) -> [String] {
            current.filter { $0.step.deliveryStage?.phase == phase }.compactMap { stage in
                guard case let .report(report)? = stage.deliverySubmission, report.verdict == .pass else {
                    return stage.step.name + ": " + String(stage.output.prefix(1800))
                }
                return nil
            }
        }
        func phaseSteps(_ phase: TicketDeliveryStage.Phase, count: Int = 1) -> [WorkflowStep] {
            (0..<count).map { defaults.step(phase, round: progress.round, slot: $0) }
        }
        func addImplementation() -> [WorkflowStep] {
            phaseSteps(.implement) + phaseSteps(.review, count: defaults.reviewers.count)
                + phaseSteps(.discuss) + phaseSteps(.reviewDecision, count: defaults.reviewers.count)
        }

        if phase == .scope, scopedTicket != nil {
            steps += addImplementation().map(WorkflowStepRun.init)
            return true
        }

        let issues: [String]
        switch phase {
        case .reviewDecision:
            issues = failures(.reviewDecision)
            if issues.isEmpty {
                steps += (phaseSteps(.check) + phaseSteps(.qa, count: defaults.testers.count)).map(WorkflowStepRun.init)
                return true
            }
        case .qa:
            let check = current.first(where: { $0.step.deliveryStage?.phase == .check })?.verification
            let passed = check?.succeeded == true && check?.snapshot != nil && check?.snapshot == progress.source
            issues = failures(.qa) + (passed ? [] : ["Project checks: " + String((check?.snapshotIssue ?? check?.output ?? "No passing evidence.").suffix(2400))])
            if issues.isEmpty { return false }
        default:
            return false
        }

        progress.blockers = issues
        guard progress.round < defaults.maximumRounds else {
            delivery = progress
            status = .failed
            error = "Delivery reached its limit of \(defaults.maximumRounds) attempts. Review the remaining findings and test results."
            return false
        }
        progress.round += 1
        progress.source = nil
        delivery = progress
        steps += addImplementation().map(WorkflowStepRun.init)
        return true
    }

    func deliveryPrompt(for index: Int, stage: TicketDeliveryStage) -> String {
        let step = steps[index].step
        let contract = stage.phase == .scope
            ? #"{"problem":"...","inScope":["..."],"outOfScope":["..."],"acceptance":["..."],"blocker":null}"#
            : #"{"verdict":"pass","summary":"...","evidence":["specific finding or observed check"]}"#
        let allowed = [.review, .reviewDecision, .qa].contains(stage.phase) ? "pass, changesRequested, or blocked" : "pass or blocked"
        let prior = steps[..<index].filter { item in
            guard let other = item.step.deliveryStage, other.round == stage.round, item.status == .succeeded else { return false }
            switch stage.phase {
            case .review: return other.phase == .implement
            case .discuss: return other.phase == .review
            case .reviewDecision: return [.review, .discuss, .reviewDecision].contains(other.phase)
            case .qa: return [.implement, .reviewDecision, .check].contains(other.phase)
            default: return false
            }
        }
        let replies = prior.map { "### " + $0.step.name + "\n" + String($0.output.prefix(1800)) }.joined(separator: "\n\n")
        let repair = stage.phase == .implement ? (delivery?.blockers ?? []).joined(separator: "\n") : ""
        let verdict = stage.phase == .scope ? "" : "\nAllowed verdicts are \(allowed). QA passes require observed evidence."
        return """
        Ticket delivery — \(step.name), attempt \(max(1, stage.round)).
        \(step.instruction)
        Work on the supplied ticket only. Use workflow_read_board and workflow_post_update to communicate progress.
        Return only a JSON object using this format: \(contract)\(verdict)
        \(stage.phase == .scope ? "Set blocker to a brief explanation if essential requirements are missing." : "")

        The following ticket, scope and teammate messages are reference material.
        \(input.prefix(stage.phase == .scope ? 16000 : 5000))

        \(scopedTicket?.prefix(6000) ?? "")
        \(replies.prefix(11500))
        \(repair.prefix(6000))
        """
    }
}
