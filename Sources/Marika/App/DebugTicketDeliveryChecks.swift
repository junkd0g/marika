#if DEBUG
import Foundation
import MarikaCore

extension DebugDriver {
    static func deliveryCheck(_ model: AppModel, phase: String) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil, let project = model.selectedProject else {
            throw DriverError("Use isolated ticket delivery fixture data")
        }
        let title = "Delivery fixture"
        if phase == "setup" || phase == "prepare" {
            let spaceID = model.selectedSpace.id
            model.updateProject(project.id) { $0.spaceID = spaceID }
            let ticketID: UUID
            if let existing = model.selectedSpace.tickets.first(where: { $0.title == title }) {
                ticketID = existing.id
            } else {
                guard let created = model.addSpaceTicket(in: spaceID) else { throw DriverError("Could not create delivery fixture ticket") }
                ticketID = created
                model.updateSpaceTicket(ticketID, in: spaceID) {
                    $0.title = title; $0.projectID = project.id
                    $0.body = "Write the final word ready to delivery-result.txt."
                }
            }
            if phase == "prepare" {
                var setup = TicketDeliveryDefaults()
                setup.scoper = TicketDeliveryAgent(model: "fixture-scope")
                setup.implementer = TicketDeliveryAgent(model: "fixture-author")
                setup.reviewers = [TicketDeliveryAgent(model: "fixture-review-a"), TicketDeliveryAgent(
                    provider: AgentKind.availableProviders.contains(.claude) ? .claude : .codex, model: "fixture-review-b")]
                setup.testers = [TicketDeliveryAgent(model: "fixture-qa-a"), TicketDeliveryAgent(
                    provider: AgentKind.availableProviders.contains(.gemini) ? .gemini : .codex, model: "fixture-qa-b")]
                setup.checkCommand = "test \"$(cat delivery-result.txt)\" = ready"
                try await model.saveTicketDeliveryDefaults(setup, projectID: project.id)
                model.agentFactoryOverride = { meta in
                    guard let area = meta.agentTask?.workspace else { throw DriverError("Delivery role has no worktree") }
                    return DeliveryFixtureAgent(root: URL(fileURLWithPath: area.workingPath))
                }
            }
            model.openTicket(ticketID)
            return
        }

        guard let ticket = model.selectedSpace.tickets.first(where: { $0.title == title }),
              let workflowID = model.project(id: project.id)?.workflowRuns?.last(where: { $0.ticketID == ticket.id && $0.delivery != nil })?.id else {
            throw DriverError("Run delivery did not start from the ticket")
        }
        for _ in 0..<800 where model.workflowTasks[workflowID] != nil { try await pause(0.05) }
        guard let run = model.workflowRun(workflowID, projectID: project.id), run.status == .completed,
              let progress = run.delivery, progress.round == 3,
              run.scopedTicket?.contains("The output is missing") == true,
              run.requiredSourceChecks.count == 1, run.requiredSourceChecks[0].succeeded == true,
              run.sourceChecks.map(\.succeeded) == [false, true],
              model.ticketLocation(ticket.id)?.ticket.work?.last?.workflowRunID == workflowID else {
            let run = model.workflowRun(workflowID, projectID: project.id)
            throw DriverError(run?.error ?? "Delivery did not complete the review and QA repair cycles")
        }
        let authorIDs = run.steps.filter { stage in
            [.implement, .discuss].contains(stage.step.deliveryStage?.phase)
        }.compactMap(\.sessionID)
        guard authorIDs.count == 6, Set(authorIDs).count == 1, let author = authorIDs.first,
              model.controllers[author]?.meta.settings.model == "fixture-author",
              run.steps.filter({ $0.step.deliveryStage?.round == 1 && $0.step.deliveryStage?.phase == .qa }).isEmpty,
              !FileManager.default.fileExists(atPath: project.path + "/delivery-result.txt") else {
            throw DriverError("Author continuity, review gates, model selection or worktree isolation failed")
        }
        for slot in 0..<2 {
            let reviews = run.steps.filter { stage in
                [.review, .reviewDecision].contains(stage.step.deliveryStage?.phase) && stage.step.deliveryStage?.slot == slot
            }
            guard reviews.count == 6, Set(reviews.compactMap(\.sessionID)).count == 1, let id = reviews[0].sessionID,
                  model.controllers[id]?.meta.settings.model == (slot == 0 ? "fixture-review-a" : "fixture-review-b") else {
                throw DriverError("Reviewer did not keep its model or conversation")
            }
        }
        let persisted = try await model.store.loadWorkspace()
        guard persisted.projects.first(where: { $0.id == project.id })?.ticketDeliveryDefaults == progress.defaults else {
            throw DriverError("Delivery defaults were not persisted")
        }
        log("One-click delivery scoped the ticket, reused both reviewers and the author, resolved review and QA failures, and attached checked work")
    }

    private actor DeliveryFixtureAgent: AgentSession {
        nonisolated let events: AsyncStream<AgentEvent>
        private let sink: AsyncStream<AgentEvent>.Continuation
        private let root: URL
        init(root: URL) {
            let stream = AsyncStream<AgentEvent>.makeStream()
            events = stream.stream; sink = stream.continuation; self.root = root
        }

        func send(_ input: UserInput) async throws {
            let headline = String(input.text.prefix(while: { !$0.isNewline }))
            let first = headline.contains("attempt 1")
            let second = headline.contains("attempt 2")
            let path = root.appendingPathComponent("delivery-result.txt")
            func report(_ verdict: String, _ summary: String) throws -> String {
                let data = try JSONSerialization.data(withJSONObject: [
                    "verdict": verdict, "summary": summary, "evidence": ["Observed fixture behavior"]
                ])
                return String(decoding: data, as: UTF8.self)
            }
            let output: String
            if headline.contains("Explain and scope") {
                output = #"{"problem":"The output is missing","inScope":["Write the final output"],"outOfScope":[],"acceptance":["The exact output is ready"]}"#
            } else if headline.contains("Implement") || headline.contains("Fix remaining") {
                if second, !input.text.contains("unresolved original review") { throw DriverError("The author lost the review finding") }
                if !first && !second, !input.text.contains("QA reproduced the wrong word") { throw DriverError("The author lost the QA finding") }
                try Data((first ? "review" : second ? "qa" : "ready").utf8).write(to: path)
                output = try report("pass", "Implemented fixture output")
            } else if headline.contains("Author replies") {
                guard input.text.contains("Initial observation A"), input.text.contains("Initial observation B") else {
                    throw DriverError("The author did not receive both reviewers' findings")
                }
                output = try report("pass", "Reply from the original author")
            } else if headline.contains("Reviewer"), headline.contains("decision") {
                guard input.text.contains("Reply from the original author"), input.text.contains("Initial observation A"),
                      input.text.contains("Initial observation B") else { throw DriverError("Reviewer did not receive the discussion") }
                let changes = first && headline.contains("Reviewer 2")
                output = try report(changes ? "changesRequested" : "pass", changes ? "unresolved original review" : "Reviewed after discussion")
            } else if headline.contains("Reviewer") {
                output = try report("pass", headline.contains("Reviewer 1") ? "Initial observation A" : "Initial observation B")
            } else if headline.contains("QA agent") {
                let passed = try String(contentsOf: path, encoding: .utf8) == "ready"
                output = try report(passed ? "pass" : "changesRequested", passed ? "Observed ready" : "QA reproduced the wrong word")
            } else { throw DriverError("Unexpected delivery turn") }
            sink.yield(.textFinished(id: UUID().uuidString, text: output, parentToolID: nil))
            sink.yield(.turnFinished(TurnSummary(outcome: .completed)))
            sink.yield(.phaseChanged(.idle))
        }
        func interrupt() async { sink.yield(.phaseChanged(.idle)) }
        func hasActiveTurn() async -> Bool { false }
        func answer(requestID: String, decision: ApprovalDecision) async {}
        func update(settings: AgentSettings) async {}
        func shutdown() async { sink.finish() }
    }
}
#endif
