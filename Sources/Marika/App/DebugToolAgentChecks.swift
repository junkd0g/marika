#if DEBUG
import Foundation
import MarikaCore

@MainActor enum DebugToolAgentChecks {
    static func api(_ model: AppModel) async throws {
        guard let project = model.selectedProject, let parent = model.selectedSession,
              let endpoint = project.apiRequests.first, let workspace = model.projectRuntimeTools[project.id]?.api,
              var draft = workspace.drafts[endpoint.id] else { throw failure("API fixture not selected") }
        draft.comparisonBaseURL = draft.baseURL + "/comparison"
        workspace.drafts[endpoint.id] = draft
        let target = ToolAgentTarget.api(endpoint: endpoint, draft: draft)
        let session = try await model.startToolAgent(target, project: project, prompt: "Send this request and compare it.")
        guard let run = model.toolAgentRuns[session.id] else { throw failure("Missing API run") }
        try require(model.selectedSession?.id == parent.id && model.layout(for: project.id).panel == .api, "API agent changed active tab or chat")
        try require((await call("tool_send_request", session: parent.id, project: project, model: model))["isError"]?.bool == true, "Project chat could invoke scoped action")
        try require((await call("tool_run_pipeline", session: session.id, project: project, model: model))["isError"]?.bool == true, "API agent could invoke a pipeline")
        try require((await call("tool_send_request", session: session.id, project: project, model: model))["isError"]?.bool == false, "Native read request failed to start")
        try await finished { !run.actionRunning }
        guard let first = workspace.result(for: endpoint.id) else { throw failure("API history missing agent request") }
        try require(first.primary.body.contains("sent-by-marika"), "Selected draft headers missing")
        try require((await call("tool_compare_request", session: session.id, project: project, model: model))["isError"]?.bool == false, "Comparison proposal failed")
        guard let proposal = run.proposal else { throw failure("Missing comparison approval") }
        try require(workspace.history.runs.count == 1 && !run.actionRunning, "Comparison ran before approval")
        workspace.drafts[endpoint.id]?.path = "/other"
        model.approveToolAction(proposal, session: session, project: project)
        try require(workspace.history.runs.count == 1 && !run.actionRunning, "Edited draft was approved using stale context")
        workspace.drafts[endpoint.id] = draft
        _ = await call("tool_compare_request", session: session.id, project: project, model: model)
        guard let approval = run.proposal else { throw failure("Missing replacement proposal") }
        model.approveToolAction(approval, session: session, project: project)
        try await finished { !run.actionRunning }
        guard let comparison = workspace.result(for: endpoint.id) else { throw failure("Missing approved comparison response") }
        try require(comparison.id != first.id && comparison.comparison != nil && !comparison.difference.isEmpty, "Native comparison result missing")
        session.interrupt()
    }

    static func pipeline(_ model: AppModel) async throws {
        guard let project = model.selectedProject, let failed = project.pipelineRuns?.last,
              let job = try await PipelineDiscovery.jobs(at: project.url).first else { throw failure("Failed pipeline fixture unavailable") }
        guard let session = model.controllers.values.first(where: {
            $0.meta.projectID == project.id && $0.meta.agentTask?.toolAgentScope?.kind == .pipelines
        }), let originalWorktree = session.meta.agentTask?.workspace?.workingPath,
              originalWorktree != project.url.path else { throw failure("Agent button did not start an isolated pipeline task") }
        guard let run = model.toolAgentRuns[session.id] else { throw failure("Agent lost the pipeline target") }
        let context = await call("tool_context", session: session.id, project: project, model: model)
        try require(context["content"]?[0]?["text"]?.string?.contains(failed.log) == true, "Selected failure wasn't provided")
        try require(failed.jobID == job.id, "Wrong fixture job")
        let cwd = URL(fileURLWithPath: originalWorktree)
        try Data("isolated-only".utf8).write(to: cwd.appendingPathComponent("worktree-sentinel"))
        let result = await call("tool_run_pipeline", session: session.id, project: project, model: model)
        try require(result["isError"]?.bool == false, result["content"]?[0]?["text"]?.string ?? "Pipeline rerun rejected")
        try await finished(seconds: 45) { model.projectRuntimeTools[project.id]?.pipeline?.active == nil }
        guard let saved = model.project(id: project.id)?.pipelineRuns?.last else { throw failure("No rerun in native history") }
        try require(saved.id == run.pipelineRunID && saved.agentSessionID == session.id && saved.status == "Passed", saved.log)
        try require(!FileManager.default.fileExists(atPath: project.url.appendingPathComponent("worktree-sentinel").path), "Agent altered the original project")
        session.interrupt()
    }

    static func call(_ name: String, session: UUID, project: Project, model: AppModel) async -> JSONValue {
        await model.performAgentTool(["name": .string(name)], callerID: session, projectID: project.id)
    }

    static func finished(seconds: Int = 12, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(condition(), "Native action did not finish")
    }

    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw failure(message) }
    }

    private static func failure(_ message: String) -> AgentError { .launchFailed(message) }
}
#endif
