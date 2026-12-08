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

    @discardableResult func startWorkflow(_ id: UUID, projectID: UUID, input: String = "", trigger: String = "Manual", key: String? = nil,
                                          ticketID: UUID? = nil) async throws -> UUID {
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
        let context = try ticketID.map { id in
            guard let location = ticketLocation(id), !location.ticket.archived, location.spaceID == project.spaceID,
                  location.ticket.projectID == projectID else { throw TicketWorkError("Choose a ticket in this project's Space.") }
            guard location.ticket.status != .done, !ticketHasActiveWork(location.ticket), !launchingTickets.contains(id),
                  !acceptingTickets.contains(id) else { throw TicketWorkError("Reopen the ticket or wait for its current work before starting a team run.") }
            return try ticketContext(id)
        }
        let runInput = [context?.prompt, input.isEmpty ? nil : input].compactMap { $0 }.joined(separator: "\n\n")
        guard runInput.count <= 16000 else { throw AgentError.launchFailed("Keep combined ticket context and workflow input under 16,000 characters.") }
        var run = WorkflowRun(workflow: definition, trigger: trigger, input: runInput, triggerKey: key)
        run.ticketID = ticketID
        run.ticketContextDigest = context?.digest
        let previousTicket = ticketID.flatMap(ticketLocation)
        updateProject(projectID) { $0.workflowRuns = ($0.workflowRuns ?? []) + [run] }
        if let previousTicket, previousTicket.ticket.status == .todo {
            updateSpaceTicket(previousTicket.ticket.id, in: previousTicket.spaceID) { $0.status = .inProgress }
        }
        guard await save() else {
            updateProject(projectID) { $0.workflowRuns?.removeAll { $0.id == run.id } }
            if let previousTicket, previousTicket.ticket.status == .todo {
                updateSpaceTicket(previousTicket.ticket.id, in: previousTicket.spaceID) { if $0.status == .inProgress { $0.status = .todo } }
            }
            throw AgentError.launchFailed("Could not save the run. No steps were started.")
        }
        runWorkflow(run.id, projectID: projectID)
        return run.id
    }

    func workflowRun(_ id: UUID, projectID: UUID) -> WorkflowRun? { project(id: projectID)?.workflowRuns?.first { $0.id == id } }
    func postWorkflowUpdate(_ id: UUID, projectID: UUID, author: String, text: String) async throws {
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty, note.utf8.count <= 2000, workflowRun(id, projectID: projectID)?.active == true else {
            throw AgentError.launchFailed("Only active workflows accept updates of up to 2,000 bytes.")
        }
        let update = WorkflowBoardUpdate(author: author, text: note)
        changeWorkflowRun(id, projectID: projectID) { $0.board = Array((($0.board ?? []) + [update]).suffix(40)) }
        guard await save() else {
            changeWorkflowRun(id, projectID: projectID) { $0.board?.removeAll { $0.id == update.id } }
            throw AgentError.launchFailed("The update could not be saved.")
        }
    }
    func changeWorkflowRun(_ id: UUID, projectID: UUID, _ update: (inout WorkflowRun) -> Void) {
        updateProject(projectID) {
            guard let index = $0.workflowRuns?.firstIndex(where: { $0.id == id }) else { return }
            update(&$0.workflowRuns![index]); $0.workflowRuns![index].updatedAt = Date()
        }
    }

    func resumeWorkflow(_ id: UUID, projectID: UUID, approve: Bool) async throws {
        if let status = workflowRun(id, projectID: projectID)?.status {
            let canResume = approve ? status == .approval : [.failed, .interrupted].contains(status)
            // The status becomes visible before the task finishes saving or sending notifications.
            if canResume { await workflowTasks[id]?.value }
        }
        guard workflowTasks[id] == nil, let previous = workflowRun(id, projectID: projectID) else { throw AgentError.launchFailed("This run is already working.") }
        var run = previous
        if approve { try run.approve() } else { try run.retry() }
        changeWorkflowRun(id, projectID: projectID) { $0 = run }
        guard await save() else {
            changeWorkflowRun(id, projectID: projectID) { $0 = previous }
            throw AgentError.launchFailed("The updated run could not be saved.")
        }
        if run.status != .completed { runWorkflow(id, projectID: projectID) }
    }

    func cancelWorkflow(_ id: UUID, projectID: UUID) {
        workflowTasks[id]?.cancel()
        for step in workflowRun(id, projectID: projectID)?.steps ?? [] where step.status == .running {
            if let sessionID = step.sessionID { controllers[sessionID]?.interrupt() }
        }
        changeWorkflowRun(id, projectID: projectID) { $0.status = .cancelled; $0.error = nil }
    }

    private struct StepResult: Sendable {
        let index: Int
        var output = ""
        var failure: String?
        var command: CommandResult?
        var verification: TaskVerificationRecord?
    }

    private func runWorkflow(_ id: UUID, projectID: UUID) {
        guard workflowTasks[id] == nil else { return }
        workflowTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { workflowTasks[id] = nil }
            do {
                guard let project = project(id: projectID), let run = workflowRun(id, projectID: projectID) else { return }
                if run.workspace == nil {
                    let isolated = try await prepareWorkflowWorkspace(for: project.url, project: project, id: id)
                    changeWorkflowRun(id, projectID: projectID) { $0.workspace = isolated }
                    guard await save() else { throw AgentError.launchFailed("Could not save the workflow workspace.") }
                }
                while let current = workflowRun(id, projectID: projectID) {
                    try Task.checkCancellation()
                    guard !isShuttingDown, current.status != .cancelled else { return }
                    var run = current
                    run.skipUnmetBranches()
                    guard let first = run.readySteps.first else {
                        run.status = run.hasUnhandledFailure ? .failed : .completed
                        if run.status == .failed {
                            run.error = run.steps.first(where: { $0.status == .failed }).map { String($0.output.prefix(2000)) }
                        }
                        changeWorkflowRun(id, projectID: projectID) { $0 = run }
                        break
                    }
                    if run.steps[first].step.kind == .approval {
                        run.status = .approval
                        run.steps[first].status = .approval
                        changeWorkflowRun(id, projectID: projectID) { $0 = run }
                        if await save() { pocket.notifyWorkflowApproval(projectID: projectID, model: self) }
                        return
                    }

                    let batch: [Int]
                    if run.steps[first].step.usesOwnWorktree == true {
                        batch = Array(run.readySteps.filter {
                            run.steps[$0].step.usesOwnWorktree == true && run.steps[$0].step.kind != .approval
                        }.prefix(AgentTaskPolicy.maxConcurrent))
                    } else {
                        batch = [first]
                    }
                    run.status = .running
                    run.error = nil
                    for index in batch {
                        run.steps[index].status = .running
                        run.steps[index].startedAt = Date()
                        run.steps[index].attempts += 1
                        if run.steps[index].step.kind == .agent { run.steps[index].sessionID = UUID() }
                    }
                    changeWorkflowRun(id, projectID: projectID) { $0 = run }
                    guard await save() else { throw AgentError.launchFailed("Could not save the step claims. No work was started.") }
                    try await executeWorkflowBatch(batch, runID: id, projectID: projectID)
                }
            } catch {
                let detail = error.localizedDescription
                changeWorkflowRun(id, projectID: projectID) {
                    guard $0.status != .cancelled else { return }
                    $0.status = error is CancellationError ? .interrupted : .failed
                    $0.error = error is CancellationError ? "The run stopped. Review the active steps before retrying." : String(detail.prefix(2000))
                    for index in $0.steps.indices where $0.steps[index].status == .running {
                        $0.steps[index].status = error is CancellationError ? .interrupted : .failed
                        $0.steps[index].output = error is CancellationError ? ($0.error ?? "") : String(detail.suffix(64000))
                    }
                }
            }
            await save()
        }
    }

    private func executeWorkflowBatch(_ batch: [Int], runID: UUID, projectID: UUID) async throws {
        let saved = await withTaskGroup(of: StepResult.self, returning: Bool.self) { group in
            for index in batch {
                group.addTask { await self.executeWorkflowStep(index, runID: runID, projectID: projectID) }
            }
            for await result in group {
                if Task.isCancelled {
                    group.cancelAll()
                    return false
                }
                changeWorkflowRun(runID, projectID: projectID) { run in
                    guard run.status != .cancelled else { return }
                    if let command = result.command, run.recordGoalCheck(at: result.index, result: command) { return }
                    run.steps[result.index].status = result.failure == nil ? .succeeded : .failed
                    run.steps[result.index].finishedAt = Date()
                    run.steps[result.index].output = String((result.failure ?? result.output).suffix(64_000))
                    run.steps[result.index].verification = result.verification
                }
                guard await save() else {
                    group.cancelAll()
                    return false
                }
            }
            return true
        }
        try Task.checkCancellation()
        guard saved else { throw AgentError.launchFailed("Could not save the step result. The run stopped.") }
    }

    private func prepareWorkflowWorkspace(for source: URL, project: Project, id: UUID) async throws -> AgentWorkspace {
        guard let isolated = try await worktreeService.create(for: source, id: id) else {
            throw AgentError.launchFailed("Workflows require a Git repository with an initial commit.")
        }
        do {
            if let command = project.tools?.setupCommand, !command.isEmpty {
                try await ProjectSetup.run(command: command, directory: URL(fileURLWithPath: isolated.workingPath), environment: gitEnvironment)
            }
            try Task.checkCancellation()
            return isolated
        } catch {
            try? await worktreeService.discard(isolated, project: project.url)
            throw error
        }
    }

    private func executeWorkflowStep(_ index: Int, runID: UUID, projectID: UUID) async -> StepResult {
        do {
            try Task.checkCancellation()
            guard let run = workflowRun(runID, projectID: projectID), let project = project(id: projectID),
                  let team = run.workspace else { throw AgentError.launchFailed("The workflow workspace is unavailable.") }
            let stage = run.steps[index]
            let step = stage.step
            let area: AgentWorkspace
            if step.usesOwnWorktree == true {
                if let existing = stage.workspace { area = existing }
                else {
                    area = try await prepareWorkflowWorkspace(for: URL(fileURLWithPath: team.workingPath), project: project, id: UUID())
                    changeWorkflowRun(runID, projectID: projectID) { $0.steps[index].workspace = area }
                    guard await save() else { throw AgentError.launchFailed("Could not save the worker's worktree.") }
                }
            } else { area = team }
            try Task.checkCancellation()
            switch step.kind {
            case .command:
                let root = URL(fileURLWithPath: area.workingPath)
                let before = step.recordsSourceCheck == true ? try await VerificationSnapshot.capture(at: root) : nil
                let result = try await Command.run(URL(fileURLWithPath: "/bin/zsh"), ["-lc", step.instruction],
                    workingDirectory: root, environment: gitEnvironment,
                    timeout: Double(step.timeoutSeconds), outputLimit: 64000)
                let output = result.output + result.errorOutput
                var failure = result.succeeded ? nil : "Command \(result.timedOut ? "timed out" : "failed (exit \(result.status))").\n" + output
                var verification: TaskVerificationRecord?
                if let before {
                    let after = try await VerificationSnapshot.capture(at: root)
                    let issue = before == after ? nil : "Source inputs changed during the check. Run it again on the final tree."
                    verification = TaskVerificationRecord(command: step.instruction, output: output,
                        succeeded: issue == nil ? result.succeeded : nil, snapshot: issue == nil ? after : nil, snapshotIssue: issue)
                    failure = failure ?? issue
                }
                return StepResult(index: index, output: output, failure: failure, command: result, verification: verification)
            case .agent:
                guard let sessionID = stage.sessionID else { throw AgentError.launchFailed("The agent launch was not claimed.") }
                let deadline = ContinuousClock.now.advanced(by: .seconds(step.timeoutSeconds))
                while !hasAgentCapacity(projectID: projectID) {
                    guard ContinuousClock.now < deadline else {
                        throw AgentError.launchFailed("The agent step timed out waiting for a project agent slot.")
                    }
                    try await Task.sleep(for: .milliseconds(200))
                }
                let session = try await launchAgent(in: project, agent: step.agent,
                    settings: AgentSettings(model: step.model, mode: step.mode), prompt: run.prompt(for: index),
                    isolated: false, name: String((run.name + ": " + step.name).prefix(80)), sessionID: sessionID,
                    sharedWorkspace: area, automationRunID: runID)
                return StepResult(index: index, output: try await waitForWorkflowAgent(session, deadline: deadline))
            case .combine:
                let sources = run.dependencies(for: index).compactMap { dependency in
                    run.steps.first { $0.step.id == dependency.stepID }?.workspace
                }
                guard sources.count == run.dependencies(for: index).count else {
                    throw AgentError.launchFailed("A worker's changes are unavailable.")
                }
                let files = try await worktreeService.combine(sources, into: team)
                return StepResult(index: index, output: files.isEmpty ? "No worker changes." : files.joined(separator: "\n"))
            case .approval:
                throw AgentError.launchFailed("Only a user can approve this step.")
            }
        } catch {
            return StepResult(index: index, failure: error.localizedDescription)
        }
    }

    private func waitForWorkflowAgent(_ session: SessionController, deadline: ContinuousClock.Instant) async throws -> String {
        do {
            while ContinuousClock.now < deadline {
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
