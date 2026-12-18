import Foundation
import MarikaCore

enum CodeReviewTarget {
    case workingChanges
    case branches(base: String, compare: String)
    case pullRequest(HostingRepository, HostingItem)
    case agentWorktree(UUID)
}

extension AppModel {
    func codeReviewSetup(for project: Project) async throws -> JSONValue {
        guard project.runtime == nil else { throw AgentError.launchFailed("Code Review uses a local Git checkout.") }
        let branches = (try? await RepositoryActions(root: project.editorURL, environment: gitEnvironment).branches()) ?? []
        let providers: [JSONValue] = signedInUsageProviders.map { provider in
            let available = capabilities[provider]?.models.filter { $0.id != "default" } ?? []
            return ["id": .string(provider.rawValue), "models": .array(available.map { ["id": .string($0.id), "name": .string($0.name)] })]
        }
        let worktrees: [JSONValue] = sessions(in: project).compactMap { session in
            guard let worktree = session.agentTask?.workspace, worktree.status != .discarded else { return nil }
            return ["id": .string(session.id.uuidString), "title": .string(session.title), "busy": .bool(controllers[session.id]?.isBusy == true)]
        }
        return [
            "repository": .string(project.editorURL.lastPathComponent), "branches": .array(branches.map(JSONValue.string)),
            "providers": .array(providers), "worktrees": .array(worktrees),
            "rules": try JSONValue(parsing: JSONEncoder().encode(project.codeReviewRules ?? []))
        ]
    }

    func proposeCodeReview(_ input: JSONValue, callerID: UUID, project: Project) async throws -> CodeReviewDraft {
        guard project.runtime == nil, !isShuttingDown else { throw AgentError.launchFailed("Code Review needs an open local project.") }
        let draft = try CodeReviewDraft(json: input, sessionID: callerID, repositoryPath: project.editorURL.path)
        let rules = Set((project.codeReviewRules ?? []).map(\.id))
        guard Set(draft.projectRuleIDs ?? []).isSubset(of: rules) else {
            throw AgentError.launchFailed("Read the current project rules and use their IDs in the draft.")
        }
        if let id = draft.worktreeID {
            guard let worktree = sessions(in: project).first(where: { $0.id == id })?.agentTask?.workspace, worktree.status != .discarded else {
                throw AgentError.launchFailed("Choose a worktree from this project's review setup.")
            }
        }
        let previous = project.codeReviewDrafts?.first { $0.sessionID == callerID }
        updateProject(project.id) {
            $0.codeReviewDrafts = ($0.codeReviewDrafts ?? []).filter { $0.sessionID != callerID } + [draft]
        }
        guard await save() else {
            updateProject(project.id) {
                guard let index = $0.codeReviewDrafts?.firstIndex(where: { $0.id == draft.id }) else { return }
                if let previous { $0.codeReviewDrafts?[index] = previous }
                else { $0.codeReviewDrafts?.remove(at: index) }
            }
            throw AgentError.launchFailed("Couldn't save the review draft. Try again.")
        }
        return draft
    }

    func discardCodeReviewDraft(_ id: UUID, projectID: UUID) {
        updateProject(projectID) { $0.codeReviewDrafts?.removeAll { $0.id == id } }
    }

    func openCodeReviewDrafts(for projectID: UUID) {
        guard let project = project(id: projectID) else { return }
        codeReviewDraftRequest = projectID
        openProject(project, tab: .review)
    }

    func saveCodeReviewRule(_ rule: CodeReviewRule, projectID: UUID) async throws {
        guard let project = project(id: projectID) else { throw AgentError.launchFailed("This project was removed.") }
        guard project.codeReviewRules?.contains(where: { $0.id == rule.id }) != true else { return }
        updateProject(projectID) { $0.codeReviewRules = ($0.codeReviewRules ?? []) + [rule] }
        guard await save() else {
            updateProject(projectID) { $0.codeReviewRules?.removeAll { $0.id == rule.id } }
            throw AgentError.launchFailed("Couldn't save the project rule. Try again.")
        }
    }

    func startCodeReview(in project: Project, target: CodeReviewTarget, instructions: String,
                         rules: [CodeReviewRule], reviewers: [CodeReviewReviewer], draftID: UUID? = nil) async throws {
        guard let current = self.project(id: project.id), current.runtime == nil, current.editorURL == project.editorURL,
              !isShuttingDown else { throw AgentError.launchFailed("Open a local repository to start a code review.") }
        if let draftID, current.codeReviewDrafts?.contains(where: { $0.id == draftID && $0.repositoryPath == current.editorURL.path }) != true {
            throw AgentError.launchFailed("Load the current draft in its original repository.")
        }
        guard !reviewers.isEmpty, reviewers.allSatisfy({ signedInUsageProviders.contains($0.provider) }) else {
            throw AgentError.launchFailed("Choose a connected provider for each reviewer.")
        }

        let repository = RepositoryActions(root: current.editorURL, environment: gitEnvironment)
        let source: CodeReviewSource, title: String, patch: String
        var repositoryPath = current.editorURL.path
        switch target {
        case .workingChanges:
            source = .workingChanges
            title = current.editorURL.lastPathComponent + " working changes"
            patch = try await repository.codeReviewWorkingPatch()
        case let .branches(base, compare):
            source = .branchComparison
            title = base + " ← " + compare
            patch = try await repository.codeReviewBranchPatch(base: base, head: compare)
        case let .pullRequest(repo, item):
            let remote = try await repository.remoteURL()
            guard try HostingRepository(remote: remote, provider: repo.provider) == repo else {
                throw AgentError.launchFailed("The repository remote changed. Reload the pull requests.")
            }
            source = .pullRequest
            title = "#\(item.number) \(item.title)"
            patch = try await GitHostingService(root: current.editorURL, environment: gitEnvironment).codeReviewDiff(repo, item: item)
        case let .agentWorktree(sessionID):
            guard let session = sessions(in: current).first(where: { $0.id == sessionID }),
                  let worktree = session.agentTask?.workspace, worktree.status != .discarded,
                  controllers[sessionID]?.isBusy != true else {
                throw AgentError.launchFailed("Choose an agent worktree whose agent is idle.")
            }
            source = .agentWorktree
            title = session.title + " worktree"
            repositoryPath = current.path
            patch = try await worktreeService.codeReviewPatch(worktree)
        }

        let snapshot = try CodeReviewSnapshot(patch: patch)
        let configuredReviewers = reviewers.map { reviewer in
            var reviewer = reviewer
            reviewer.model = modelSettings(AgentSettings(model: reviewer.model), for: reviewer.provider, workflow: .codeReview).model
            return reviewer
        }
        let run = try CodeReviewRun(source: source, target: title, repositoryPath: repositoryPath, snapshot: snapshot,
                                    instructions: instructions, rules: rules, reviewers: configuredReviewers)
        try await store.saveCodeReviewSnapshot(snapshot, id: run.id, projectID: current.id)
        guard let latest = self.project(id: current.id), !isShuttingDown else {
            await store.deleteCodeReviewSnapshot(run.id, projectID: current.id)
            throw AgentError.launchFailed("The project closed while saving this review.")
        }
        if let draftID, latest.codeReviewDrafts?.contains(where: { $0.id == draftID }) != true {
            await store.deleteCodeReviewSnapshot(run.id, projectID: current.id)
            throw AgentError.launchFailed("This draft has changed or already been used. Open Agent drafts to load the current version.")
        }
        updateProject(current.id) {
            $0.codeReviewRuns = ($0.codeReviewRuns ?? []) + [run]
            if let draftID { $0.codeReviewDrafts?.removeAll { $0.id == draftID } }
        }
        guard await save() else {
            updateCodeReview(run.id, projectID: current.id) {
                $0.assignments[0].error = "Couldn't save the review. Resume it to try again."
            }
            return
        }
        updateCodeReview(run.id, projectID: current.id) { $0.isPaused = false }
        Task { await runCodeReviews() }
    }

    func updateCodeReview(_ id: UUID, projectID: UUID, _ change: (inout CodeReviewRun) -> Void) {
        updateProject(projectID) { project in
            guard let index = project.codeReviewRuns?.firstIndex(where: { $0.id == id }),
                  var run = project.codeReviewRuns?[index] else { return }
            change(&run)
            project.codeReviewRuns?[index] = run
        }
    }

    func recoverCodeReviews() {
        for project in workspace.projects where project.codeReviewRuns != nil {
            let sessions = Set(sessions(in: project).map(\.id))
            for run in project.codeReviewRuns ?? [] where run.assignments.contains(where: { $0.status == .starting }) {
                updateCodeReview(run.id, projectID: project.id) { $0.recover(sessionIDs: sessions) }
            }
        }
    }

    func resumeCodeReview(_ id: UUID, projectID: UUID) {
        updateCodeReview(id, projectID: projectID) { $0.isPaused = false }
        Task { await runCodeReviews() }
    }

    func retryCodeReviewReviewer(_ assignmentID: UUID, runID: UUID, projectID: UUID) {
        updateCodeReview(runID, projectID: projectID) { run in
            guard let index = run.assignments.firstIndex(where: { $0.id == assignmentID && $0.status == .failed }) else { return }
            run.assignments[index].status = .queued
            run.assignments[index].error = nil
        }
        resumeCodeReview(runID, projectID: projectID)
    }

    func runCodeReviews() async {
        guard !runningCodeReviews, !isShuttingDown, isReady, !workspaceLoadFailed else { return }
        runningCodeReviews = true
        defer { runningCodeReviews = false }
        for projectID in workspace.projects.map(\.id) {
            while !isShuttingDown, hasAgentCapacity(projectID: projectID), let project = project(id: projectID),
                  let run = project.codeReviewRuns?.first(where: { !$0.isPaused && $0.assignments.contains { $0.status == .queued } }),
                  let assignment = run.assignments.first(where: { $0.status == .queued }) {
                await launchCodeReviewReviewer(assignment, in: run, project: project)
            }
        }
    }

    private func launchCodeReviewReviewer(_ assignment: CodeReviewAssignment, in run: CodeReviewRun, project: Project) async {
        func setStatus(_ status: CodeReviewAssignment.Status, error: String? = nil, pause: Bool = false) {
            updateCodeReview(run.id, projectID: project.id) { latest in
                guard let index = latest.assignments.firstIndex(where: { $0.id == assignment.id }) else { return }
                latest.assignments[index].status = status
                latest.assignments[index].error = error
                if pause { latest.isPaused = true }
            }
        }

        setStatus(.starting)
        guard await save() else {
            setStatus(.queued, error: "Couldn't save progress. Resume this review to try again.", pause: true)
            return
        }
        guard !isShuttingDown, hasAgentCapacity(projectID: project.id) else {
            setStatus(.queued)
            return
        }
        let reviewer = assignment.reviewer
        do {
            guard signedInUsageProviders.contains(reviewer.provider) else {
                throw AgentError.launchFailed("Connect \(reviewer.provider.shortName) in Settings and retry.")
            }
            try await launchAgent(in: project, agent: reviewer.provider, settings: AgentSettings(model: reviewer.model, mode: .plan),
                                  prompt: run.prompt(for: assignment), isolated: false,
                                  name: String(("Review · " + reviewer.provider.shortName + " · " + run.target).prefix(80)),
                                  sessionID: assignment.id, modelWorkflow: .codeReview, codeReviewRunID: run.id)
            setStatus(.started)
        } catch {
            setStatus(.failed, error: error.localizedDescription)
        }
    }
}
