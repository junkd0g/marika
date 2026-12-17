import Foundation
import Testing
@testable import MarikaCore

struct TicketDeliveryTests {
    @Test func requiresConcreteQAAndSeparatesScopeFromVerdicts() throws {
        #expect(throws: TicketWorkError.self) {
            try TicketDeliverySubmission.parse(#"{"verdict":"pass","summary":"Looks fine","evidence":[]}"#, phase: .qa)
        }
        #expect(throws: TicketWorkError.self) {
            try TicketDeliverySubmission.parse(#"{"verdict":"pass","summary":"Ready","evidence":["Observed output"]}"#, phase: .scope)
        }
        let result = try TicketDeliverySubmission.parse("""
        ```json
        {"verdict":"changesRequested","summary":"Reproduced the issue","evidence":["The saved output was incorrect"]}
        ```
        """, phase: .qa)
        #expect(result.markdown.contains("The saved output was incorrect"))
    }

    @Test func blockingReviewAtTheAttemptLimitPreventsQA() throws {
        let selected = TicketDeliveryAgent(model: "chosen-model")
        var defaults = TicketDeliveryDefaults()
        defaults.scoper = selected
        defaults.implementer = selected
        defaults.reviewers = [selected, selected]
        defaults.testers = [selected]
        defaults.checkCommand = "swift test"
        defaults.maximumRounds = 1
        try defaults.validate()
        var run = WorkflowRun(delivering: defaults, ticketKey: "TASK-1", input: "Correct the observed output")
        run.steps[0].status = .succeeded
        run.steps[0].deliverySubmission = try TicketDeliverySubmission.parse(
            #"{"problem":"Incorrect output","inScope":["Output"],"outOfScope":[],"acceptance":["Exact result"]}"#,
            phase: .scope)
        let addedReview = run.advanceDelivery()
        #expect(addedReview)
        #expect(run.steps.count == 7)
        for index in run.steps.indices where index > 0 {
            run.steps[index].status = .succeeded
            if run.steps[index].step.deliveryStage?.phase == .reviewDecision {
                run.steps[index].deliverySubmission = try TicketDeliverySubmission.parse(
                    #"{"verdict":"changesRequested","summary":"Incorrect output","evidence":["A mismatch remains"]}"#,
                    phase: .reviewDecision)
            }
        }
        let continued = run.advanceDelivery()
        #expect(!continued && run.status == .failed)
        #expect(run.steps.allSatisfy { $0.step.deliveryStage?.phase != .qa })
        #expect(run.delivery?.blockers.count == 2)
        let restored = try JSONDecoder().decode(WorkflowRun.self, from: JSONEncoder().encode(run))
        #expect(restored == run)
    }
}
