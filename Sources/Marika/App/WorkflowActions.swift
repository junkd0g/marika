import AppKit
import MarikaCore

extension AppModel {
    func saveWorkflow(_ definition: AutomationWorkflow, projectID: UUID) async throws {
        try definition.validate()
        var definition = definition
        let previous = project(id: projectID)?.workflows?.first { $0.id == definition.id }
        if definition.scheduleEnabled {
            definition.nextRun = previous?.cron == definition.cron && previous?.scheduleEnabled == true && previous?.timeZoneID == definition.timeZoneID
                ? previous?.nextRun : try definition.next(after: Date())
        } else { definition.nextRun = nil }
        updateProject(projectID) {
            var definitions = $0.workflows ?? []
            if let index = definitions.firstIndex(where: { $0.id == definition.id }) { definitions[index] = definition }
            else { definitions.append(definition) }
            $0.workflows = definitions
        }
        guard await save() else { throw AgentError.launchFailed("The workflow could not be saved.") }
        await configureWorkflowWebhooks()
    }

    @discardableResult func startWorkflow(_ id: UUID, projectID: UUID, input: String = "", trigger: String = "Manual", key: String? = nil) async throws -> UUID {
        guard !isShuttingDown, isReady, !workspaceLoadFailed, let project = project(id: projectID),
              let definition = project.workflows?.first(where: { $0.id == id }) else { throw AgentError.launchFailed("This workflow is unavailable.") }
        try definition.validate()
        guard project.runtime == nil else { throw AgentError.launchFailed("Workflows currently require a local Git project.") }
        if let key, let previous = project.workflowRuns?.first(where: { $0.workflowID == id && $0.triggerKey == key }) { return previous.id }
        let allRuns: [WorkflowRun] = workspace.projects.flatMap { project in project.workflowRuns ?? [] }
        let runningCount = allRuns.filter { run in run.status == .ready || run.status == .running }.count
        guard runningCount < 4 else {
            throw AgentError.launchFailed("Four workflows are already running. Wait for one to finish.")
        }
        guard project.workflowRuns?.contains(where: { $0.workflowID == id && $0.active }) != true else { throw AgentError.launchFailed("This workflow already has an active run.") }
        guard input.count <= 16000 else { throw AgentError.launchFailed("Keep workflow input under 16,000 characters.") }
        let run = WorkflowRun(workflow: definition, trigger: trigger, input: input, triggerKey: key)
        updateProject(projectID) { $0.workflowRuns = ($0.workflowRuns ?? []) + [run] }
        guard await save() else {
            updateProject(projectID) { $0.workflowRuns?.removeAll { $0.id == run.id } }
            throw AgentError.launchFailed("Could not save the run. No steps were started.")
        }
        runWorkflow(run.id, projectID: projectID)
        return run.id
    }

    func workflowRun(_ id: UUID, projectID: UUID) -> WorkflowRun? { project(id: projectID)?.workflowRuns?.first { $0.id == id } }
    func changeWorkflowRun(_ id: UUID, projectID: UUID, _ update: (inout WorkflowRun) -> Void) {
        updateProject(projectID) {
            guard let index = $0.workflowRuns?.firstIndex(where: { $0.id == id }) else { return }
            update(&$0.workflowRuns![index]); $0.workflowRuns![index].updatedAt = Date()
        }
    }

    func resumeWorkflow(_ id: UUID, projectID: UUID, approve: Bool) async throws {
        guard workflowTasks[id] == nil, var run = workflowRun(id, projectID: projectID) else { throw AgentError.launchFailed("This run is already working.") }
        if approve { try run.approve() } else { try run.retry() }
        changeWorkflowRun(id, projectID: projectID) { $0 = run }
        guard await save() else { throw AgentError.launchFailed("The updated run could not be saved.") }
        if run.status != .completed { runWorkflow(id, projectID: projectID) }
    }

    func cancelWorkflow(_ id: UUID, projectID: UUID) {
        workflowTasks[id]?.cancel()
        if let run = workflowRun(id, projectID: projectID), let index = run.currentIndex, let session = run.steps[index].sessionID {
            controllers[session]?.interrupt()
        }
        changeWorkflowRun(id, projectID: projectID) { $0.status = .cancelled; $0.error = nil }
    }

    private func runWorkflow(_ id: UUID, projectID: UUID) {
        guard workflowTasks[id] == nil else { return }
        workflowTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { workflowTasks[id] = nil }
            do {
                guard let project = project(id: projectID), var run = workflowRun(id, projectID: projectID) else { return }
                if run.workspace == nil {
                    let isolated = try await worktreeService.create(for: project.url, id: run.id)
                    guard let isolated else { throw AgentError.launchFailed("Workflows require a Git repository with an initial commit.") }
                    do {
                        if let command = project.tools?.setupCommand, !command.isEmpty {
                            try await ProjectSetup.run(command: command, directory: URL(fileURLWithPath: isolated.workingPath), environment: gitEnvironment)
                        }
                        try Task.checkCancellation()
                    } catch { try? await worktreeService.discard(isolated, project: project.url); throw error }
                    changeWorkflowRun(id, projectID: projectID) { $0.workspace = isolated }
                    guard await save() else { throw AgentError.launchFailed("Could not save the workflow workspace.") }
                }
                while let current = workflowRun(id, projectID: projectID), let index = current.currentIndex {
                    try Task.checkCancellation()
                    guard !isShuttingDown, current.status != .cancelled else { return }
                    run = current
                    let step = run.steps[index].step
                    if step.kind == .approval {
                        changeWorkflowRun(id, projectID: projectID) { $0.status = .approval; $0.steps[index].status = .approval }
                        await save(); return
                    }
                    let sessionID = UUID()
                    changeWorkflowRun(id, projectID: projectID) {
                        $0.status = .running; $0.error = nil
                        $0.steps[index].status = .running; $0.steps[index].startedAt = Date(); $0.steps[index].attempts += 1
                        if step.kind == .agent { $0.steps[index].sessionID = sessionID }
                    }
                    // Persist the claim before a command or agent can touch the worktree.
                    guard await save() else { throw AgentError.launchFailed("Could not save the step claim. No work was started.") }
                    try Task.checkCancellation()
                    let output: String
                    if step.kind == .command {
                        guard let directory = run.workspace?.workingPath else { throw AgentError.launchFailed("The workflow worktree is missing.") }
                        let result = try await Command.run(URL(fileURLWithPath: "/bin/zsh"), ["-lc", step.instruction],
                            workingDirectory: URL(fileURLWithPath: directory), environment: gitEnvironment,
                            timeout: Double(step.timeoutSeconds), outputLimit: 64000)
                        guard result.succeeded else { throw AgentError.launchFailed("Command \(result.timedOut ? "timed out" : "failed (exit \(result.status))").\n" + result.output + result.errorOutput) }
                        output = result.output + result.errorOutput
                    } else {
                        guard let project = self.project(id: projectID), let isolated = run.workspace else { throw AgentError.launchFailed("The workflow project is unavailable.") }
                        let session = try await launchAgent(in: project, agent: step.agent,
                            settings: AgentSettings(model: step.model, mode: step.mode), prompt: run.prompt(for: index),
                            isolated: false, name: String((run.name + ": " + step.name).prefix(80)), sessionID: sessionID, sharedWorkspace: isolated, automationRunID: id)
                        output = try await waitForWorkflowAgent(session, timeout: step.timeoutSeconds)
                    }
                    try Task.checkCancellation()
                    guard workflowRun(id, projectID: projectID)?.status != .cancelled else { return }
                    changeWorkflowRun(id, projectID: projectID) {
                        $0.steps[index].status = .succeeded; $0.steps[index].finishedAt = Date(); $0.steps[index].output = String(output.suffix(64000))
                    }
                    guard await save() else { throw AgentError.launchFailed("Could not save the step result; the run has stopped.") }
                }
                changeWorkflowRun(id, projectID: projectID) { if $0.status != .cancelled { $0.status = .completed } }
            } catch {
                let detail = error.localizedDescription
                changeWorkflowRun(id, projectID: projectID) {
                    guard $0.status != .cancelled else { return }
                    $0.status = error is CancellationError ? .interrupted : .failed
                    $0.error = error is CancellationError ? "The run stopped. Review the active step before retrying." : String(detail.prefix(2000))
                    if let index = $0.currentIndex {
                        $0.steps[index].status = error is CancellationError ? .interrupted : .failed
                        $0.steps[index].output = error is CancellationError ? ($0.error ?? "") : String(detail.suffix(64000))
                    }
                }
            }
            await save()
        }
    }

    private func waitForWorkflowAgent(_ session: SessionController, timeout: Int) async throws -> String {
        let deadline = Date().addingTimeInterval(Double(timeout))
        do {
            while Date() < deadline {
                try Task.checkCancellation()
                if !session.isBusy {
                    if let summary = TaskCompletionSummary(items: session.items) {
                        guard summary.outcome == .completed else { throw AgentError.launchFailed("Agent step ended as \(summary.outcome.rawValue).") }
                        await session.awaitTurnFinalization()
                        if session.isBusy { continue }
                        return session.items.reversed().compactMap { if case .assistant(let text) = $0.content { text } else { nil } }.first ?? "Agent completed."
                    }
                    if let failure = session.items.reversed().compactMap({ if case .notice(let notice) = $0.content, notice.level == .error { notice.text } else { nil } }).first {
                        throw AgentError.launchFailed(failure)
                    }
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw AgentError.launchFailed("Agent step timed out.")
        } catch { session.interrupt(); throw error }
    }

    func recoverWorkflows() async {
        for project in workspace.projects {
            for run in project.workflowRuns ?? [] where run.status == .running || run.status == .ready {
                changeWorkflowRun(run.id, projectID: project.id) {
                    if $0.status == .ready { $0.status = .running }
                    $0.recover()
                }
            }
        }
        await save()
        await configureWorkflowWebhooks()
    }
    func runWorkflowSchedules(now: Date = Date()) async {
        guard !isShuttingDown, !workspaceLoadFailed else { return }
        for project in workspace.projects {
            for definition in project.workflows ?? [] where definition.scheduleEnabled && (definition.nextRun ?? .distantFuture) <= now {
                if project.workflowRuns?.contains(where: { $0.workflowID == definition.id && $0.active }) == true { continue }
                do {
                    let next = try definition.next(after: now)
                    updateProject(project.id) { value in
                        if let index = value.workflows?.firstIndex(where: { $0.id == definition.id }) { value.workflows?[index].nextRun = next }
                    }
                    guard await save() else { return }
                    _ = try await startWorkflow(definition.id, projectID: project.id, trigger: "Schedule")
                } catch { workflowServerError = error.localizedDescription }
            }
        }
    }

    func configureWorkflowWebhooks() async {
        let generation = UUID()
        workflowServerGeneration = generation
        workflowServer?.stop(); workflowServer = nil; workflowEndpoint = nil; workflowServerError = nil
        guard !isShuttingDown, workspace.projects.contains(where: { $0.workflows?.contains(where: \.webhookEnabled) == true }) else { return }
        let key = "workflow-webhook-token"
        let token = Keychain.read(account: key) ?? (UUID().uuidString + UUID().uuidString)
        guard Keychain.write(token, account: key), let port = UInt16(exactly: workspace.preferences.workflowWebhookPort ?? 8742), port > 1024 else {
            workflowServerError = "Save a webhook port between 1025 and 65535 and unlock Keychain."; return
        }
        do {
            let server = try BrowserBridgeServer(token: token, port: port, path: "/workflows", responseStatus: { $0["error"] == nil ? 202 : 409 }) { [weak self] request in
                guard let self else { return ["error": "The app is closed."] }
                return await self.receiveWorkflowWebhook(request)
            }
            workflowServer = server
            let endpoint = try await server.start()
            guard workflowServerGeneration == generation, !isShuttingDown else { server.stop(); return }
            workflowEndpoint = endpoint
        } catch { if workflowServerGeneration == generation { workflowServerError = error.localizedDescription; workflowServer = nil } }
    }
    func receiveWorkflowWebhook(_ request: JSONValue) async -> JSONValue {
        do {
            guard let projectID = request["projectID"]?.string.flatMap(UUID.init(uuidString:)),
                  let workflowID = request["workflowID"]?.string.flatMap(UUID.init(uuidString:)),
                  let definition = project(id: projectID)?.workflows?.first(where: { $0.id == workflowID }), definition.webhookEnabled,
                  let key = request["eventID"]?.string, !key.isEmpty, key.count <= 200 else {
                throw AgentError.launchFailed("Provide projectID, an enabled workflowID, and an eventID under 200 characters.")
            }
            let input = String(decoding: try (request["input"] ?? .null).serialized(), as: UTF8.self)
            let runID = try await startWorkflow(workflowID, projectID: projectID, input: input, trigger: "Webhook", key: "webhook:" + key)
            return ["runID": .string(runID.uuidString)]
        } catch { return ["error": .string(error.localizedDescription)] }
    }
    func copyWorkflowWebhook(projectID: UUID, workflowID: UUID) {
        guard let endpoint = workflowEndpoint, let token = Keychain.read(account: "workflow-webhook-token") else { return }
        let sample = "POST \(endpoint)\nAuthorization: Bearer \(token)\nContent-Type: application/json\n\n{\"projectID\":\"\(projectID)\",\"workflowID\":\"\(workflowID)\",\"eventID\":\"unique-event-id\",\"input\":{\"request\":\"Investigate the reported issue\"}}"
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(sample, forType: .string)
    }
}
