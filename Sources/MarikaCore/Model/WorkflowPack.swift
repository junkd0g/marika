import Foundation

public enum WorkflowPack: String, CaseIterable, Identifiable, Sendable {
    case shipTicket = "Ship a Ticket"
    case browserRegression = "Browser Regression"
    case releaseDay = "Release Day"

    public var id: String { rawValue }

    public func makeWorkflow() -> AutomationWorkflow {
        switch self {
        case .shipTicket:
            var workflow = AutomationWorkflow.agentTeam
            workflow.name = rawValue
            var check = WorkflowStep(name: "Verify the combined source", kind: .command, instruction: "")
            check.recordsSourceCheck = true
            workflow.steps.insert(check, at: workflow.steps.count - 1)
            return workflow
        case .browserRegression:
            var observe = WorkflowStep(name: "Collect browser evidence", kind: .agent, instruction:
                "Use the Browser with project sharing enabled. Reproduce the supplied scenario on the user-provided preview, capture screenshots, and report observed results for each expected state. Use a project QA baseline when it is available. Leave external data unchanged.")
            observe.mode = .plan
            return AutomationWorkflow(name: rawValue, steps: [observe,
                .init(name: "Review browser results", kind: .approval, instruction: "Inspect the screenshots and visual comparisons and confirm the observed result.")])
        case .releaseDay:
            var review = WorkflowStep(name: "Review release scope", kind: .agent, instruction:
                "Read the project release instructions and the supplied release scope. Draft release notes and identify missing checks or deployment steps. Leave publishing to the user.")
            review.mode = .plan
            var workflow = AutomationWorkflow(name: rawValue, steps: [
                .init(name: "Check source whitespace", kind: .command, instruction: "git show --format= --check HEAD"),
                review, .init(name: "Review release candidate", kind: .approval, instruction: "Check the exact candidate, required CI jobs, and notes in QA → Release before publishing.")
            ])
            workflow.cron = "0 10 * * FRI"
            return workflow
        }
    }
}
