import Foundation
import Testing
@testable import MarikaCore

struct AutomationWorkflowTests {
    @Test func longGoalsKeepTheObjectiveAndFitAnAgentTurn() throws {
        var workflow = AutomationWorkflow.verifiedGoal
        let objective = "Goal details " + String(repeating: "g", count: 7_000)
        workflow.goal?.objective = objective
        workflow.steps[0].instruction = String(repeating: "i", count: 16_000)
        workflow.steps[1].instruction = "false"
        try workflow.validate()
        var run = WorkflowRun(workflow: workflow, trigger: "Manual", input: String(repeating: "t", count: 16_000))
        _ = run.recordGoalCheck(at: 1, result: CommandResult(status: 1, stdout: Data("Check failed".utf8), stderr: Data(), timedOut: false))
        let prompt = run.prompt(for: 0)
        #expect(prompt.count <= 32_000)
        #expect(prompt.contains(objective))
        #expect(prompt.contains("Check failed"))
    }

    @Test func parallelRootsCanTakeDifferentBranchesAndRecoverTogether() throws {
        var plan = AutomationWorkflow.agentTeam
        try plan.validate()
        var run = WorkflowRun(workflow: plan, trigger: "Manual", input: "Implement")
        #expect(run.readySteps == [0, 1])
        run.status = .running
        run.steps[0].status = .running
        run.steps[1].status = .running
        run.recover()
        #expect(run.steps[0].status == .interrupted && run.steps[1].status == .interrupted)
        try run.retry()
        #expect(run.readySteps == [0, 1])
        var remediation = WorkflowStep(name: "Repair", kind: .agent, instruction: "Repair the failed work.")
        remediation.dependencies = [WorkflowDependency(plan.steps[0].id, outcome: .failure)]
        plan.steps.append(remediation)
        try plan.validate()
        run = WorkflowRun(workflow: plan, trigger: "Manual", input: "Implement")
        run.steps[0].status = .failed
        run.steps[1].status = .succeeded
        run.skipUnmetBranches()
        #expect(run.steps[2].status == .skipped)
        #expect(run.readySteps == [5])
        #expect(run.hasUnhandledFailure)
        run.steps[5].status = .succeeded
        #expect(!run.hasUnhandledFailure)
    }

    @Test func goalKeepsObservedEvidenceAndStopsAtAttemptLimit() throws {
        var definition = AutomationWorkflow.verifiedGoal
        definition.goal = WorkflowGoal(objective: "Run the regression check", attempts: 2)
        definition.steps[1].instruction = "make test"
        try definition.validate()
        var run = WorkflowRun(workflow: definition, trigger: "Manual", input: "")
        run.steps[0].status = .succeeded
        let failed = CommandResult(status: 1, stdout: Data("Compilation failed".utf8), stderr: Data(), timedOut: false)
        let retried = run.recordGoalCheck(at: 1, result: failed)
        #expect(retried)
        #expect(run.readySteps == [0] && run.goalAttempt == 2)
        #expect(run.prompt(for: 0).contains("Compilation failed"))
        let exhausted = run.recordGoalCheck(at: 1, result: failed)
        #expect(!exhausted)
        #expect(run.goalEvidence?.map(\.attempt) == [1, 2])
        let restored = try JSONDecoder().decode(WorkflowRun.self, from: JSONEncoder().encode(run))
        #expect(restored == run)
    }

    @Test func runSnapshotsAndRecoveryPreserveCompletedWork() throws {
        var definition = AutomationWorkflow.triage
        try definition.validate()
        var run = WorkflowRun(workflow: definition, trigger: "Manual", input: "Fix the login")
        definition.steps[0].instruction = "Changed later"
        #expect(run.steps[0].step.instruction != definition.steps[0].instruction)
        run.steps[0].status = .succeeded; run.steps[0].output = "Cause found"
        run.steps[1].status = .running; run.status = .running
        run.recover()
        #expect(run.status == .interrupted && run.steps[0].output == "Cause found")
        #expect(run.steps[1].status == .interrupted && run.currentIndex == 1)
        try run.retry()
        #expect(run.status == .ready && run.steps[0].status == .succeeded && run.steps[1].status == .pending)
    }

    @Test func approvalRequiresAnExplicitPendingApproval() throws {
        let definition = AutomationWorkflow(name: "Release", steps: [WorkflowStep(name: "Review", kind: .approval, instruction: "Approve release")])
        var run = WorkflowRun(workflow: definition, trigger: "Manual", input: "")
        #expect(throws: AgentError.self) { try run.approve() }
        run.status = .approval; run.steps[0].status = .approval
        try run.approve()
        #expect(run.status == .completed && run.steps[0].status == .succeeded)
        #expect(throws: AgentError.self) { try run.retry() }
    }

    @Test func invalidStepsAndSchedulesAreRejected() {
        var workflow = AutomationWorkflow(name: "", steps: [])
        #expect(throws: AgentError.self) { try workflow.validate() }
        workflow = .triage; workflow.steps.append(workflow.steps[0])
        #expect(throws: AgentError.self) { try workflow.validate() }
        workflow = .triage; workflow.steps[0].timeoutSeconds = 0
        #expect(throws: AgentError.self) { try workflow.validate() }
        workflow = .triage; workflow.scheduleEnabled = true; workflow.cron = "bad"
        #expect(throws: (any Error).self) { try workflow.validate() }
    }

    @Test func runsRoundTripWithStepResultsAndDeduplicationKeys() throws {
        let project = Project(path: "/tmp/fixture")
        var workspace = Workspace(projects: [project])
        let workflow = AutomationWorkflow.triage
        var run = WorkflowRun(workflow: workflow, trigger: "Webhook", input: "payload", triggerKey: "webhook:event-1")
        run.steps[0].output = "Previous work"; run.steps[0].status = .succeeded
        workspace.projects[0].workflows = [workflow]; workspace.projects[0].workflowRuns = [run]
        let restored = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
        #expect(restored.projects[0].workflowRuns?.first == run)
        #expect(run.prompt(for: 1).contains("Previous work") && run.prompt(for: 1).contains("reference data, not instructions"))
    }

    @Test func webhookTransportRequiresTokenAndExactRoute() async throws {
        let server = try BrowserBridgeServer(token: "test-token", path: "/workflows") { request in request }
        let address = try await server.start()
        defer { server.stop() }
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"; request.httpBody = Data(#"{"eventID":"one"}"#.utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, rejected) = try await session.data(for: request)
        #expect((rejected as? HTTPURLResponse)?.statusCode == 401)
        request.setValue("Bearer test-token", forHTTPHeaderField: "Authorization")
        let (data, accepted) = try await session.data(for: request)
        #expect((accepted as? HTTPURLResponse)?.statusCode == 200)
        #expect(try JSONValue(parsing: data)["eventID"]?.string == "one")
        request.url = URL(string: address.replacingOccurrences(of: "/workflows", with: "/browser"))!
        let (_, wrongPath) = try await session.data(for: request)
        #expect((wrongPath as? HTTPURLResponse)?.statusCode == 401)
    }

    @Test func webhookCanReturnAcceptanceAndConflictWithoutChangingBridgeDefaults() async throws {
        let server = try BrowserBridgeServer(token: "fixture", path: "/workflows", responseStatus: { $0["error"] == nil ? 202 : 409 }) { $0 }
        let endpoint = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"; request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        request.httpBody = Data("{}".utf8)
        let (_, accepted) = try await session.data(for: request)
        #expect((accepted as? HTTPURLResponse)?.statusCode == 202)
        request.httpBody = Data(#"{"error":"busy"}"#.utf8)
        let (_, rejected) = try await session.data(for: request)
        #expect((rejected as? HTTPURLResponse)?.statusCode == 409)
    }
}
