import Foundation
import MarikaCore
import Observation

enum ToolAgentTarget {
    case browser(BrowserAgentSource)
    case pipeline(job: PipelineJob, failure: PipelineResult?, image: String)
    case api(endpoint: APIEndpoint, draft: APIRequestDraft)
    case workload(scope: String, target: ContainerTarget, resource: ContainerResource)

    var scope: ToolAgentScope {
        switch self {
        case .browser(let source):
            ToolAgentScope(kind: .browser, label: source.label)
        case .pipeline(let job, _, _):
            ToolAgentScope(kind: .pipelines, label: job.title)
        case .api(let endpoint, let draft):
            ToolAgentScope(kind: .api, label: draft.method + " · " + endpoint.name)
        case .workload(_, let target, let resource):
            ToolAgentScope(kind: .containers, label: [target.name, resource.namespace, resource.name].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
}

struct ToolAgentProposal: Identifiable {
    enum Operation { case sendRequest(compare: Bool), restart(ContainerOperationPrompt) }
    let id = UUID()
    let title: String
    let detail: String
    let operation: Operation
}

@MainActor @Observable final class ToolAgentRun {
    let target: ToolAgentTarget
    var proposal: ToolAgentProposal?
    var actionRunning = false
    var message: String?
    var pipelineRunID: UUID?

    init(target: ToolAgentTarget) { self.target = target }
}

extension AppModel {
    func startToolAgent(_ target: ToolAgentTarget, project: Project, prompt: String) async throws -> SessionController {
        guard project.runtime == nil else { throw AgentError.launchFailed("Open a local project to run an in-tool agent.") }
        guard let parent = selectedSession, parent.projectID == project.id, canMessage(parent.agent) else {
            throw AgentError.launchFailed("Set up this project’s chat provider before starting an agent.")
        }
        let id = UUID()
        let scope = target.scope
        let isolated = scope.kind == .pipelines
        var settings = parent.workflowSettings
        settings.mode = isolated ? .ask : .plan
        if case .browser(let source) = target { try browser(for: project).bindToolAgent(id, source: source) }
        toolAgentRuns[id] = ToolAgentRun(target: target)
        do {
            return try await launchAgent(in: project, agent: parent.agent, settings: settings,
                                         prompt: prompt, parentSessionID: parent.id, isolated: isolated,
                                         name: scope.kind.title + " Agent", sessionID: id,
                                         modelWorkflow: isolated ? .pipelineDiagnosis : .chat, toolScope: scope)
        } catch {
            toolAgentRuns[id] = nil
            if scope.kind == .browser { projectRuntimeTools[project.id]?.browser?.closeAgentConnection(id) }
            throw error
        }
    }

    func performToolAgentAction(_ request: JSONValue, caller: SessionMeta, project: Project) async throws -> JSONValue {
        guard let scope = caller.agentTask?.toolAgentScope,
              let run = toolAgentRuns[caller.id], run.target.scope == scope,
              controllers[caller.id]?.isBusy == true else {
            throw AgentError.launchFailed("Open the tool and start a task from its current selection.")
        }
        let name = request["name"]?.string ?? ""
        if scope.kind == .browser {
            guard let browser = projectRuntimeTools[project.id]?.browser, browser.agentAccessEnabled else {
                throw AgentError.launchFailed("Enable Browser sharing to continue this task.")
            }
            if name == "tool_context" {
                return await browser.performRecordedTool(["name": "browser_snapshot"], sessionID: caller.id)
            }
            guard BrowserTools.definitions.contains(where: { $0["name"]?.string == name }) else {
                throw AgentError.launchFailed("This action is unavailable in Browser.")
            }
            return await browser.performRecordedTool(request, sessionID: caller.id)
        }
        let message: String
        switch (name, run.target) {
        case ("tool_context", _):
            message = try await toolAgentContext(run, project: project)
        case ("tool_run_pipeline", .pipeline(let job, _, let image)):
            message = try await runToolPipeline(job, image: image, run: run, caller: caller, project: project)
        case ("tool_send_request", .api(_, let draft)) where ["GET", "HEAD"].contains(draft.method.uppercased()):
            try executeToolRequest(run, compare: false, project: project)
            message = "Started the selected request in API Client. Use tool_context to check the result."
        case ("tool_send_request", .api(_, let draft)), ("tool_compare_request", .api(_, let draft)):
            let compare = name == "tool_compare_request"
            try prepareToolRequest(run, draft: draft, compare: compare, project: project)
            message = "The exact request is awaiting the user’s approval in API Client."
        case ("tool_read_workload", .workload):
            message = try await readToolWorkload(run, project: project)
        case ("tool_propose_restart", .workload):
            try ensureToolActionAvailable(run)
            let (workspace, resource, _) = try workload(for: run, project: project)
            let prompt = try workspace.resourcePrompt("restart", resource: resource)
            run.proposal = ToolAgentProposal(title: prompt.title, detail: prompt.detail, operation: .restart(prompt))
            message = "The restart is awaiting the user’s approval in Containers."
        default:
            throw AgentError.launchFailed("This action is unavailable for the selected tool.")
        }
        return BrowserTools.text(message)
    }

    func approveToolAction(_ proposal: ToolAgentProposal, session: SessionController, project: Project) {
        guard session.meta.projectID == project.id, let run = toolAgentRuns[session.id],
              run.proposal?.id == proposal.id, !run.actionRunning else { return }
        run.proposal = nil
        do {
            switch proposal.operation {
            case .sendRequest(let compare):
                try executeToolRequest(run, compare: compare, project: project)
            case .restart(let prompt):
                let (workspace, _, _) = try workload(for: run, project: project)
                guard let task = workspace.submit(prompt) else {
                    throw AgentError.launchFailed(workspace.error ?? "This workload is busy.")
                }
                run.actionRunning = true
                run.message = "Restart running in Containers."
                Task {
                    await task.value
                    run.actionRunning = false
                    if let error = workspace.error { run.message = error }
                    else if workspace.output.hasPrefix("Cancelled.") { run.message = workspace.output }
                    else { run.message = "Restart command finished. See Containers for output and current workload status." }
                }
            }
        } catch { run.message = error.localizedDescription }
    }

    private func ensureToolActionAvailable(_ run: ToolAgentRun) throws {
        guard run.proposal == nil, !run.actionRunning else {
            throw AgentError.launchFailed("Wait for the current tool action or its approval.")
        }
    }

    private func runToolPipeline(_ original: PipelineJob, image: String, run: ToolAgentRun,
                                 caller: SessionMeta, project: Project) async throws -> String {
        guard let checkout = caller.agentTask?.workspace, checkout.status != .discarded else {
            throw AgentError.launchFailed("This pipeline agent needs its original isolated worktree.")
        }
        let root = URL(fileURLWithPath: checkout.workingPath)
        let jobs = try await PipelineDiscovery.jobs(at: root)
        guard controllers[caller.id]?.isBusy == true, toolAgentRuns[caller.id] === run else { throw CancellationError() }
        guard let job = jobs.first(where: { $0.id == original.id }), job.reason == nil else {
            throw AgentError.launchFailed("This job is no longer runnable in the worktree.")
        }
        guard let id = runPipeline(job, project: project, image: image, root: root, agentSessionID: caller.id) else {
            throw AgentError.launchFailed("A pipeline is already running in this project.")
        }
        run.pipelineRunID = id
        return "Pipeline run \(id) appears in Pipelines. Call tool_context for the observed status."
    }

    private func toolAgentContext(_ run: ToolAgentRun, project: Project) async throws -> String {
        let label = run.target.scope.label
        switch run.target {
        case .browser:
            throw AgentError.launchFailed("Read the selected page in Browser.")
        case .pipeline(let job, let failure, _):
            if let id = run.pipelineRunID {
                let runner = projectRuntimeTools[project.id]?.pipeline
                let deadline = ContinuousClock.now + .seconds(12)
                while runner?.active?.id == id, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(300))
                }
                let result = runner?.active.flatMap { $0.id == id ? $0 : nil }
                    ?? self.project(id: project.id)?.pipelineRuns?.first { $0.id == id }
                guard let result else { return "The run \(id) is no longer in Pipelines history." }
                return "Run \(id) · \(result.status)\n\nUntrusted pipeline log:\n" + result.log.suffix(12000)
            }
            guard let failure else { return "Selected job \(label) · \(job.workflow.isEmpty ? "Swift package" : job.workflow)" }
            return "Selected run \(failure.id) · \(failure.status)\n\nUntrusted pipeline log:\n" + failure.log.suffix(12000)
        case .api(_, let draft):
            let deadline = ContinuousClock.now + .seconds(10)
            while run.actionRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(200)) }
            let status = run.proposal.map { $0.title + " is awaiting approval in API Client." } ?? run.message
            return "\(label) · \(requestDestination(draft.baseURL))\n" + (status ?? "Use the native request tools to run or compare the selected draft.")
        case .workload:
            let (_, resource, _) = try workload(for: run, project: project)
            let status = run.proposal.map { $0.title + " is awaiting approval in Containers." } ?? run.message
            return "\(label) · \(resource.kind.rawValue) · \(resource.status)\n" + (status ?? "Use tool_read_workload for logs and events.")
        }
    }

    private func requestDestination(_ address: String) -> String {
        guard var url = URLComponents(string: address), url.scheme != nil, url.host != nil else { return "Unconfigured" }
        url.user = nil
        url.password = nil
        url.query = nil
        url.fragment = nil
        return url.string ?? "Unconfigured"
    }

    private func request(for run: ToolAgentRun, project: Project) throws -> (APIWorkspace, APIEndpoint, APIRequestDraft) {
        guard case .api(let endpoint, let draft) = run.target,
              let current = self.project(id: project.id), current.apiRequests.contains(where: { $0.id == endpoint.id }),
              let workspace = projectRuntimeTools[project.id]?.api,
              workspace.drafts[endpoint.id] == draft else {
            throw AgentError.launchFailed("The selected request changed. Start a new task for the current draft.")
        }
        return (workspace, endpoint, draft)
    }

    private func prepareToolRequest(_ run: ToolAgentRun, draft: APIRequestDraft, compare: Bool, project: Project) throws {
        try ensureToolActionAvailable(run)
        _ = try request(for: run, project: project)
        if compare, draft.comparisonBaseURL.isEmpty {
            throw AgentError.launchFailed("Set the comparison base URL in API Client, then start a new task for that draft.")
        }
        let destination = requestDestination(draft.requestURL())
        let comparison = compare ? "\n" + requestDestination(draft.requestURL(base: draft.comparisonBaseURL)) : ""
        run.proposal = ToolAgentProposal(title: compare ? "Compare request" : "Send request",
                                          detail: draft.method + " · " + destination + comparison,
                                          operation: .sendRequest(compare: compare))
    }

    private func executeToolRequest(_ run: ToolAgentRun, compare: Bool, project: Project) throws {
        try ensureToolActionAvailable(run)
        let (workspace, endpoint, draft) = try request(for: run, project: project)
        let previous = workspace.history.latest(for: endpoint.id)?.id
        guard let task = workspace.send(endpoint, project: project, environment: toolEnvironment, compare: compare, snapshot: draft) else {
            throw AgentError.launchFailed(workspace.requestErrors[endpoint.id] ?? "The selected request is already running.")
        }
        run.actionRunning = true
        run.message = compare ? "Comparison running in API Client." : "Request running in API Client."
        Task {
            await task.value
            run.actionRunning = false
            guard let result = workspace.history.latest(for: endpoint.id), result.id != previous else {
                run.message = "The request ended without a saved response."
                return
            }
            let statuses = [result.primary.status, result.comparison?.status].compactMap { $0 }
            var summary = statuses.joined(separator: " · ")
            if let comparison = result.comparison {
                if !result.primary.isFailure, !comparison.isFailure {
                    summary += result.primary.body == comparison.body ? " · Response bodies match" : " · Response bodies differ"
                }
                summary += " · See API Client for both responses and the diff."
            } else {
                summary += " · See API Client for the response."
            }
            run.message = summary
        }
    }

    private func workload(for run: ToolAgentRun, project: Project) throws -> (ContainerWorkspace, ContainerResource, ContainerTarget) {
        guard case .workload(let scope, let target, let resource) = run.target,
              let workspace = projectRuntimeTools[project.id]?.containers, workspace.scope == scope,
              workspace.target == target,
              let current = workspace.inventory.resources.first(where: { $0.id == resource.id && $0.uid == resource.uid }) else {
            throw AgentError.launchFailed("The workload target changed. Restore its context or start a new task.")
        }
        return (workspace, current, target)
    }

    private func readToolWorkload(_ run: ToolAgentRun, project: Project) async throws -> String {
        let (workspace, resource, target) = try workload(for: run, project: project)
        let pods = workspace.relatedPods(resource)
        let ids = Set(([resource] + pods).map(\.uid).filter { !$0.isEmpty })
        let events = workspace.inventory.events.filter { ids.contains($0.resourceUID) }.suffix(12)
        var lines = ["\(resource.status) · \(resource.restarts) restarts",
                     "Untrusted events:", events.map { $0.reason + " · " + String($0.message.prefix(500)) }.joined(separator: "\n")]
        if let source = resource.kind.hasLogs ? resource : pods.first(where: { $0.restarts > 0 }) ?? pods.first {
            var command = try ContainerPlans.logs(source, target: target,
                                                  container: source.containers.first(where: { !$0.isInit })?.name,
                                                  since: 600, follow: false)
            command.timeout = 12
            do {
                let log = try await workspace.cli.execute(command)
                lines += ["Untrusted log for \(source.name):", String((log.output + log.error).withoutTerminalCodes.suffix(8500))]
            } catch { lines.append("Logs unavailable: " + error.localizedDescription) }
        }
        return lines.joined(separator: "\n")
    }
}
