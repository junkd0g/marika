import MarikaCore
import SwiftUI

struct ProjectCodeReviewView: View {
    private enum Page { case form, runs, drafts, results }
    private struct RuleEdit: Identifiable {
        let id = UUID()
        var rule: CodeReviewRule?
        var reuse = false
    }

    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    let project: Project
    @State private var source: CodeReviewSource = .workingChanges
    @State private var base = ""
    @State private var compare = ""
    @State private var branches: [String] = []
    @State private var branchRoot: URL?
    @State private var worktreeID: UUID?
    @State private var hosting: GitHostingWorkspace?
    @State private var instructions = ""
    @State private var reviewers: [CodeReviewReviewer] = []
    @State private var localRules: [CodeReviewRule] = []
    @State private var selectedRules: Set<UUID> = []
    @State private var ruleEdit: RuleEdit?
    @State private var proposedProjectRuleIDs: Set<UUID> = []
    @State private var page = Page.form
    @State private var activeDraft: CodeReviewDraft?
    @State private var requestedPullRequest: Int?
    @State private var submitting = false
    @State private var scopeError: String?
    @State private var submitError: String?

    private var worktrees: [SessionMeta] {
        model.sessions(in: project).filter {
            guard let worktree = $0.agentTask?.workspace else { return false }
            return worktree.status != .discarded
        }
    }

    private var rules: [CodeReviewRule] { (project.codeReviewRules ?? []) + localRules }
    private var selectedRun: CodeReviewRun? {
        project.codeReviewRuns?.first { $0.id == model.codeReviewResultIDs[project.id] }
    }

    private var target: CodeReviewTarget? {
        switch source {
        case .workingChanges: return .workingChanges
        case .branchComparison:
            guard branchRoot == project.editorURL, branches.contains(base), branches.contains(compare), base != compare else { return nil }
            return .branches(base: base, compare: compare)
        case .pullRequest:
            guard let hosting, hosting.root == project.editorURL, !hosting.busy,
                  let repository = hosting.repository, repository.provider == hosting.provider,
                  let item = hosting.selected else { return nil }
            return .pullRequest(repository, item)
        case .agentWorktree:
            guard let worktreeID, worktrees.contains(where: { $0.id == worktreeID }),
                  model.controllers[worktreeID]?.isBusy != true else { return nil }
            return .agentWorktree(worktreeID)
        }
    }

    private var canSubmit: Bool {
        (activeDraft == nil || activeDraft?.repositoryPath == project.editorURL.path) &&
        target != nil && !reviewers.isEmpty && reviewers.allSatisfy { model.signedInUsageProviders.contains($0.provider) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(page == .drafts ? "Drafts" : page == .runs ? "Review runs" : page == .results ? "Review results" : "New code review")
                    .font(.title2.bold())
                Spacer()
                if page != .drafts {
                    Button("Drafts") { page = .drafts }
                        .buttonStyle(WorkspaceButtonStyle(compact: true))
                        .disabled(submitting)
                        #if DEBUG
                            .background(DebugViewMarker(name: "code-review-agent-drafts"))
                        #endif
                }
                Button(page == .form || page == .results ? "Review runs" : activeDraft == nil ? "New code review" : "Back to draft") {
                    model.codeReviewResultIDs[project.id] = nil
                    page = page == .form || page == .results ? .runs : .form
                }
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                    .disabled(submitting)
                    #if DEBUG
                        .background(DebugViewMarker(name: "code-review-toggle-runs"))
                    #endif
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            Divider()
            if project.runtime != nil {
                ContentUnavailableView("Open a local repository", systemImage: "checklist",
                                       description: Text("Code Review uses a local Git checkout."))
            } else {
                switch page {
                case .form: form
                case .runs: runList
                case .drafts: draftsList
                case .results:
                    if let selectedRun { CodeReviewResultsView(project: project, run: selectedRun).id(selectedRun.id) }
                    else { runList }
                }
            }
        }
        .background(Theme.canvas)
        .onAppear {
            if activeDraft == nil { selectedRules = Set((project.codeReviewRules ?? []).map(\.id)) }
            addInitialReviewer()
            if selectedRun != nil { page = .results }
        }
        .onChange(of: model.signedInUsageProviders) { addInitialReviewer() }
        .onChange(of: model.codeReviewDraftRequest, initial: true) {
            guard model.codeReviewDraftRequest == project.id else { return }
            page = .drafts
            model.codeReviewDraftRequest = nil
            model.codeReviewResultIDs[project.id] = nil
        }
        .sheet(item: $ruleEdit) { edit in
            CodeReviewRuleEditor(rule: edit.rule, reuse: edit.reuse) { rule, reuse in
                if reuse {
                    try await model.saveCodeReviewRule(rule, projectID: project.id)
                    localRules.removeAll { $0.id == rule.id }
                } else if let i = localRules.firstIndex(where: { $0.id == rule.id }) {
                    localRules[i] = rule
                } else {
                    localRules.append(rule)
                }
                proposedProjectRuleIDs.remove(rule.id)
                selectedRules.insert(rule.id)
            }
        }
    }

    private var form: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if model.signedInUsageProviders.isEmpty {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Connect a reviewer").font(.headline)
                                Text("Sign in to run a review. You can save this draft now.").foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Open Settings") { openSettings() }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        }.workspaceCard(padding: 16)
                    }
                    if let activeDraft {
                        Label(activeDraft.title, systemImage: "text.badge.checkmark")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        if activeDraft.repositoryPath != project.editorURL.path {
                            Text("Select \(URL(fileURLWithPath: activeDraft.repositoryPath).lastPathComponent) to run this draft.")
                                .font(.caption).foregroundStyle(Theme.attention)
                        }
                    }
                    section("Review scope") { scope }
                    section("Instructions") {
                        TextField("What should every reviewer look for?", text: $instructions, axis: .vertical)
                            .lineLimit(3...8)
                            .textFieldStyle(.workspace)
                            .accessibilityLabel("Shared review instructions")
                    }
                    if !reviewers.isEmpty || !model.signedInUsageProviders.isEmpty {
                        section("Reviewers") { reviewerList }
                    }
                    section("Rules") { ruleList }
                }
                .padding(22)
                .frame(maxWidth: 960)
                .frame(maxWidth: .infinity)
            }
            .disabled(submitting)
            .task(id: project.editorURL.path + "|" + source.rawValue + "|" + (activeDraft?.id.uuidString ?? "")) {
                submitError = nil
                await loadScope()
            }
            Divider()
            VStack(alignment: .trailing, spacing: 8) {
                if let submitError {
                    Text(submitError).font(.callout).foregroundStyle(Theme.attention).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    if submitting { ProgressView().controlSize(.small) }
                    Button("Cancel") {
                        resetDraft()
                        model.switchPanel(.changes)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(submitting)
                    Button("Save draft") { Task { await saveDraft() } }
                        .buttonStyle(WorkspaceButtonStyle(kind: reviewers.isEmpty ? .primary : .secondary))
                        .disabled(submitting || (activeDraft != nil && activeDraft?.repositoryPath != project.editorURL.path))
                    if !reviewers.isEmpty {
                        Button(reviewers.count == 1 ? "Run 1 reviewer" : "Run \(reviewers.count) reviewers") {
                            Task { await submit() }
                        }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                            .disabled(!canSubmit || submitting)
                            #if DEBUG
                            .background(DebugViewMarker(name: "code-review-run"))
                            #endif
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
    }

    private var draftsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if (project.codeReviewDrafts ?? []).isEmpty {
                    ContentUnavailableView("No drafts", systemImage: "text.badge.checkmark",
                                           description: Text("Save a review here or ask an agent in Chat to prepare one."))
                }
                ForEach((project.codeReviewDrafts ?? []).reversed()) { draft in
                    section(draft.title) {
                        Text(URL(fileURLWithPath: draft.repositoryPath).lastPathComponent + " · " + (draft.source?.rawValue ?? "Choose a source"))
                            .font(.callout).foregroundStyle(.secondary)
                        Text("\(draft.reviewers.count) reviewers · \(draft.rules.count) proposed rules")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Load draft") { loadDraft(draft) }
                                .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                                .disabled(project.editorURL.path != draft.repositoryPath)
                                .help(project.editorURL.path == draft.repositoryPath ? "Open the draft in the review form" : "Select the draft’s repository to load it")
                                #if DEBUG
                                    .background(DebugViewMarker(name: "code-review-load-draft"))
                                #endif
                            Button("Dismiss") {
                                if activeDraft?.id == draft.id { resetDraft() }
                                model.discardCodeReviewDraft(draft.id, projectID: project.id)
                            }
                            .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
    }

    private var scope: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) { sourceField; targetFields }
                VStack(alignment: .leading, spacing: 9) { sourceField; targetFields }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let scopeError {
                Text(scopeError).font(.caption).foregroundStyle(Theme.attention).textSelection(.enabled)
            }
        }
    }

    private var sourceField: some View {
        WorkspaceFormField(title: "Source") {
            WorkspaceSelect(title: "Source", selection: $source, options: CodeReviewSource.allCases,
                            label: { $0.rawValue }, height: 32)
        }
        .frame(minWidth: 155, maxWidth: 240)
    }

    @ViewBuilder private var targetFields: some View {
        switch source {
        case .workingChanges:
            WorkspaceFormField(title: "Repository") {
                Text(project.editorURL.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                    .frame(minHeight: 32)
                    .help(project.editorURL.path)
            }
        case .branchComparison:
            WorkspaceFormField(title: "Base") { branchPicker("Base branch", selection: $base) }
            WorkspaceFormField(title: "Compare") { branchPicker("Compare branch", selection: $compare) }
        case .pullRequest:
            if let hosting, hosting.root == project.editorURL {
                pullRequestFields(hosting)
            } else { ProgressView().controlSize(.small).padding(.top, 18) }
        case .agentWorktree:
            let available = worktrees.filter { model.controllers[$0.id]?.isBusy != true }
            WorkspaceFormField(title: "Worktree") {
                WorkspaceSelect(title: "Worktree", selection: $worktreeID, options: [nil] + available.map { Optional($0.id) },
                                label: { id in
                                    worktrees.first { $0.id == id }?.title ?? (available.isEmpty ? "No idle worktrees" : "Choose a worktree")
                                }, height: 32)
            }
            .frame(minWidth: 145, maxWidth: 340)
        }
    }

    private func branchPicker(_ title: String, selection: Binding<String>) -> some View {
        WorkspaceSelect(title: title, selection: selection, options: branches.isEmpty ? [""] : branches,
                        label: { $0.isEmpty ? "Choose a branch" : $0 }, height: 32)
            .frame(minWidth: 145, maxWidth: 240)
            .disabled(branches.isEmpty)
    }

    private func pullRequestFields(_ workspace: GitHostingWorkspace) -> some View {
        @Bindable var hosting = workspace
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom) {
                WorkspaceFormField(title: "Host") {
                    WorkspaceSelect(title: "Git host", selection: $hosting.provider, options: GitHostingProvider.allCases,
                                    label: { $0.rawValue }, height: 32)
                        .disabled(hosting.busy)
                }
                Button("Refresh") { Task { await fetchPullRequests(workspace, number: requestedPullRequest) } }.disabled(hosting.busy)
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
            }
            .onChange(of: hosting.provider) { Task { await fetchPullRequests(workspace, number: requestedPullRequest) } }
            WorkspaceFormField(title: "Pull request") {
                WorkspaceSelect(title: "Pull request", selection: $hosting.selectedID,
                                options: hosting.items.map { Optional($0.id) }, label: { id in
                                    guard let item = hosting.items.first(where: { $0.id == id }) else { return "Choose a pull request" }
                                    return "#\(item.number) \(item.title)"
                                }, height: 32)
                .disabled(hosting.busy || hosting.items.isEmpty)
            }
            if requestedPullRequest != nil {
                Button("Browse pull requests") {
                    requestedPullRequest = nil
                    Task { await fetchPullRequests(workspace) }
                }
                .disabled(hosting.busy)
            }
            if hosting.hasMore || hosting.page > 1 {
                HStack {
                    Button("Previous") { Task { await fetchPullRequests(workspace, page: workspace.page - 1) } }
                        .disabled(hosting.busy || hosting.page <= 1)
                    Text("Page \(hosting.page)").font(.caption)
                    Button("Next") { Task { await fetchPullRequests(workspace, page: workspace.page + 1) } }
                        .disabled(hosting.busy || !hosting.hasMore)
                }
            }
            if hosting.busy { ProgressView().controlSize(.small) }
            if let error = hosting.error { Text(error).font(.caption).foregroundStyle(Theme.attention) }
            if hosting.items.isEmpty, !hosting.busy, hosting.error == nil { Text("No open pull requests.").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(minWidth: 190, maxWidth: 420)
    }

    private var reviewerList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($reviewers) { $reviewer in
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 10) {
                        reviewerProvider($reviewer).frame(minWidth: 120)
                        reviewerModel($reviewer).frame(minWidth: 160)
                        reviewerFocus($reviewer).frame(minWidth: 150)
                        removeReviewer(reviewer.id)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .bottom) { reviewerProvider($reviewer); reviewerModel($reviewer); removeReviewer(reviewer.id) }
                        reviewerFocus($reviewer)
                    }
                }
                .onChange(of: reviewer.provider) { reviewer.model = nil }
            }
            Button { addReviewer() } label: { Label("Add reviewer", systemImage: "plus") }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
                .disabled(model.signedInUsageProviders.isEmpty)
                #if DEBUG
                    .background(DebugViewMarker(name: "code-review-add"))
                #endif
        }
    }

    private func reviewerProvider(_ reviewer: Binding<CodeReviewReviewer>) -> some View {
        let provider = reviewer.wrappedValue.provider
        return WorkspaceFormField(title: "Provider") {
            WorkspaceSelect(title: "Reviewer provider", selection: reviewer.provider, options: model.signedInUsageProviders,
                            label: { model.signedInUsageProviders.contains($0) ? $0.shortName : provider.shortName + " · Disconnected" },
                            height: 32)
        }
    }

    private func reviewerModel(_ reviewer: Binding<CodeReviewReviewer>) -> some View {
        let provider = reviewer.wrappedValue.provider
        let options = model.capabilities[provider]?.models.filter { $0.id != "default" } ?? []
        return WorkspaceFormField(title: "Model") {
            WorkspaceSelect(title: "Reviewer model", selection: reviewer.model, options: [nil] + options.map { Optional($0.id) },
                            label: { id in id.map { model.modelName($0, for: provider) }
                                ?? model.defaultModelLabel(for: provider, workflow: .codeReview) }, height: 32)
        }
    }

    private func reviewerFocus(_ reviewer: Binding<CodeReviewReviewer>) -> some View {
        WorkspaceFormField(title: "Focus") {
            TextField("Optional", text: reviewer.focus).textFieldStyle(.workspace).accessibilityLabel("Reviewer focus")
        }
    }

    private func removeReviewer(_ id: UUID) -> some View {
        Button { reviewers.removeAll { $0.id == id } } label: { Image(systemName: "xmark").frame(width: 14, height: 18) }
            .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
            .accessibilityLabel("Remove reviewer")
            .help("Remove reviewer")
    }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(rules) { rule in
                HStack {
                    Toggle(isOn: Binding(get: { selectedRules.contains(rule.id) }, set: { selected in
                        if selected { selectedRules.insert(rule.id) } else { selectedRules.remove(rule.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.name)
                            Text(rule.instructions).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .help(rule.instructions)
                    Spacer()
                    if localRules.contains(where: { $0.id == rule.id }) {
                        Button(proposedProjectRuleIDs.contains(rule.id) ? "Save to project…" : "Edit…") {
                            ruleEdit = RuleEdit(rule: rule, reuse: proposedProjectRuleIDs.contains(rule.id))
                        }
                        .buttonStyle(WorkspaceButtonStyle(compact: true))
                        #if DEBUG
                            .background(DebugViewMarker(name: "code-review-edit-draft-rule"))
                        #endif
                    }
                }
            }
            Button { ruleEdit = RuleEdit() } label: { Label("New rule", systemImage: "plus") }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
                #if DEBUG
                    .background(DebugViewMarker(name: "code-review-new-rule"))
                #endif
        }
    }

    private var runList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if (project.codeReviewRuns ?? []).isEmpty {
                    ContentUnavailableView {
                        Label("Catch issues before you commit", systemImage: "checklist")
                    } description: {
                        Text("Choose reviewers and check your working changes. Findings will appear here.")
                    } actions: {
                        Button("Review uncommitted changes") { source = .workingChanges; page = .form }
                    }
                }
                ForEach((project.codeReviewRuns ?? []).reversed()) { run in
                    section(run.target) {
                        HStack {
                            Text("\(run.source.rawValue) · \(run.files) changed files").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(run.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                            Button("View results") {
                                model.codeReviewResultIDs[project.id] = run.id
                                page = .results
                            }
                            .buttonStyle(WorkspaceButtonStyle(compact: true))
                            #if DEBUG
                                .background(DebugViewMarker(name: "code-review-view-results"))
                            #endif
                        }
                        if run.isPaused, run.assignments.contains(where: { $0.status == .queued }) {
                            Button("Resume review") { model.resumeCodeReview(run.id, projectID: project.id) }
                        }
                        ForEach(run.assignments) { assignment in
                            runReviewer(assignment, runID: run.id)
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
    }

    private func runReviewer(_ assignment: CodeReviewAssignment, runID: UUID) -> some View {
        let reviewer = assignment.reviewer
        let modelName = reviewer.model.map { model.modelName($0, for: reviewer.provider) } ?? "Default model"
        let chat = model.workspace.sessions.first { $0.id == assignment.id }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(reviewer.provider.shortName + " · " + modelName).font(.callout)
                Spacer()
                switch assignment.status {
                case .queued: Text("Queued").foregroundStyle(.secondary)
                case .starting: Text("Starting…").foregroundStyle(.secondary)
                case .started:
                    if chat != nil {
                        if model.controllers[assignment.id]?.isBusy == true { ProgressView().controlSize(.small) }
                        Button("Open chat") { model.openAgentChat(assignment.id) }
                    } else { Text("Chat removed").foregroundStyle(.secondary) }
                case .failed: Button("Retry") { model.retryCodeReviewReviewer(assignment.id, runID: runID, projectID: project.id) }
                }
            }
            if !reviewer.focus.isEmpty { Text(reviewer.focus).font(.caption).foregroundStyle(.secondary) }
            if let error = assignment.error { Text(error).font(.caption).foregroundStyle(Theme.attention).textSelection(.enabled) }
        }
        .padding(.vertical, 4)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .workspaceCard(padding: 15)
    }

    private func addReviewer() {
        let providers = model.signedInUsageProviders
        guard let first = providers.first else { return }
        let provider = providers.first { provider in !reviewers.contains { $0.provider == provider } } ?? first
        reviewers.append(CodeReviewReviewer(provider: provider))
    }

    private func addInitialReviewer() {
        if reviewers.isEmpty { addReviewer() }
    }

    private func loadScope() async {
        let directory = project.editorURL
        scopeError = nil
        switch source {
        case .branchComparison:
            do {
                let loaded = try await RepositoryActions(root: directory, environment: model.gitEnvironment).branches()
                guard !Task.isCancelled, source == .branchComparison, model.project(id: project.id)?.editorURL == directory else { return }
                branches = loaded
                branchRoot = directory
                if activeDraft?.source != .branchComparison {
                    if !loaded.contains(base) { base = loaded.first { $0 == "main" || $0 == "master" } ?? loaded.first ?? "" }
                    if !loaded.contains(compare) { compare = loaded.first { $0 != base } ?? "" }
                }
                if loaded.count < 2 { scopeError = "Create a second local branch to compare." }
            } catch {
                if !Task.isCancelled, source == .branchComparison, project.editorURL == directory { scopeError = error.localizedDescription }
            }
        case .pullRequest:
            if hosting?.root == directory { return }
            let workspace = GitHostingWorkspace(root: directory, environment: model.gitEnvironment)
            await workspace.detect()
            guard !Task.isCancelled, source == .pullRequest, model.project(id: project.id)?.editorURL == directory else { return }
            if !workspace.remote.isEmpty { await fetchPullRequests(workspace, number: requestedPullRequest) }
            guard !Task.isCancelled, model.project(id: project.id)?.editorURL == directory else { return }
            hosting = workspace
        default: break
        }
    }

    private func fetchPullRequests(_ workspace: GitHostingWorkspace, page: Int = 1, number: Int? = nil) async {
        guard !workspace.busy else { return }
        workspace.page = page
        workspace.repository = nil
        workspace.items = []
        workspace.hasMore = false
        workspace.selectedID = nil
        await workspace.refresh(pullRequest: number)
        if activeDraft != nil, number == nil { workspace.selectedID = nil }
    }

    private func saveDraft() async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        let projectRules = (project.codeReviewRules ?? []).filter { selectedRules.contains($0.id) }
        let proposed: [JSONValue] = localRules.filter { selectedRules.contains($0.id) }.map {
            ["name": .string($0.name), "instructions": .string($0.instructions),
             "saveToProject": .bool(proposedProjectRuleIDs.contains($0.id))]
        }
        do {
            var input: [String: JSONValue] = [
                "title": .string(activeDraft?.title ?? String((project.name + " · " + source.rawValue).prefix(150))),
                "source": .string(source.rawValue), "instructions": .string(instructions),
                "reviewers": try JSONValue(parsing: JSONEncoder().encode(reviewers)),
                "projectRuleIDs": .array(projectRules.map { .string($0.id.uuidString) }),
                "rules": .array(proposed)
            ]
            switch source {
            case .workingChanges: break
            case .branchComparison:
                input["base"] = .string(base)
                input["compare"] = .string(compare)
            case .pullRequest:
                if let number = hosting?.selected?.number ?? requestedPullRequest { input["pullRequestNumber"] = .int(Int64(number)) }
            case .agentWorktree:
                if let worktreeID { input["worktreeID"] = .string(worktreeID.uuidString) }
            }
            // Manual drafts get independent origins so they cannot overwrite a chat's draft.
            let draft = try await model.proposeCodeReview(.object(input), callerID: activeDraft?.sessionID ?? UUID(), project: project)
            loadDraft(draft)
            submitError = nil
            page = .drafts
        } catch { submitError = error.localizedDescription }
    }

    private func loadDraft(_ draft: CodeReviewDraft) {
        guard project.editorURL.path == draft.repositoryPath else { return }
        activeDraft = draft
        source = draft.source ?? .workingChanges
        base = draft.base ?? ""
        compare = draft.compare ?? ""
        worktreeID = draft.worktreeID
        requestedPullRequest = draft.pullRequestNumber
        hosting = nil
        instructions = draft.instructions
        reviewers = draft.reviewers
        addInitialReviewer()
        let saved = Set((project.codeReviewRules ?? []).map(\.id))
        localRules = draft.rules.map(\.rule).filter { !saved.contains($0.id) }
        proposedProjectRuleIDs = Set(draft.rules.filter(\.saveToProject).map(\.rule.id))
        selectedRules = Set(draft.projectRuleIDs ?? Array(saved)).union(draft.rules.map(\.rule.id))
        page = .form
    }

    private func resetDraft() {
        source = .workingChanges
        activeDraft = nil
        requestedPullRequest = nil
        proposedProjectRuleIDs = []
        instructions = ""
        reviewers = []
        addInitialReviewer()
        localRules = []
        selectedRules = Set((project.codeReviewRules ?? []).map(\.id))
        submitError = nil
    }

    private func submit() async {
        guard !submitting, let target, canSubmit else { return }
        submitting = true
        submitError = nil
        defer { submitting = false }
        do {
            try await model.startCodeReview(in: project, target: target, instructions: instructions,
                                            rules: rules.filter { selectedRules.contains($0.id) }, reviewers: reviewers, draftID: activeDraft?.id)
            resetDraft()
            page = .runs
        } catch {
            submitError = error.localizedDescription
        }
    }
}

private struct CodeReviewRuleEditor: View {
    private enum Scope: String, CaseIterable { case review = "This review", project = "Project rules" }

    @Environment(\.dismiss) private var dismiss
    let save: (CodeReviewRule, Bool) async throws -> Void
    private let rule: CodeReviewRule?
    @State private var name = ""
    @State private var instructions = ""
    @State private var scope = Scope.review
    @State private var saving = false
    @State private var error: String?

    init(rule: CodeReviewRule?, reuse: Bool, save: @escaping (CodeReviewRule, Bool) async throws -> Void) {
        self.rule = rule
        self.save = save
        _name = State(initialValue: rule?.name ?? "")
        _instructions = State(initialValue: rule?.instructions ?? "")
        _scope = State(initialValue: reuse ? .project : .review)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(rule == nil ? "New rule" : "Edit rule").font(.title2.bold())
            VStack(alignment: .leading, spacing: 5) {
                Text("Name").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                TextField("Require regression tests", text: $name).textFieldStyle(.workspace).accessibilityLabel("Rule name")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Rule for reviewers").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                TextField("Describe what reviewers should check.", text: $instructions, axis: .vertical)
                    .lineLimit(4...9)
                    .textFieldStyle(.workspace)
                    .accessibilityLabel("Rule for reviewers")
            }
            WorkspaceFormField(title: "Save to") {
                WorkspaceTabPicker(title: "Save rule to", selection: $scope, options: Scope.allCases, label: { $0.rawValue })
            }
            if let error { Text(error).font(.callout).foregroundStyle(Theme.attention) }
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle())
                Button("Save rule") { Task { await submit() } }.keyboardShortcut(.defaultAction)
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    #if DEBUG
                        .background(DebugViewMarker(name: "code-review-save-rule"))
                    #endif
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(22)
        .frame(width: 470)
        #if DEBUG
            .background(DebugViewMarker(name: "code-review-rule-editor"))
        #endif
    }

    private func submit() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await save(CodeReviewRule(id: rule?.id ?? UUID(), name: name, instructions: instructions), scope == .project)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
