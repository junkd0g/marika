import Foundation
import Observation

private extension ToolCall {
    var progressDetail: String { detail.isEmpty ? "" : " " + detail }
}

/// One session as the app sees it: reduces agent events into a transcript the UI renders.
@MainActor
@Observable
public final class SessionController: Identifiable {
    public typealias AgentFactory = @MainActor (SessionMeta) async throws -> any AgentSession

    public private(set) var meta: SessionMeta { didSet { publishLiveChange() } }
    public private(set) var reportedModel: String?
    public private(set) var items: [TranscriptItem] = [] {
        didSet {
            if isBusy { lastProgressAt = Date() }
            publishLiveChange()
        }
    }
    public private(set) var lastProgressAt: Date?
    private var currentTool: ToolCall? {
        guard isBusy, phase != .waitingForUser, activity != "Stopping" else { return nil }
        for item in items.reversed() {
            if case .turnEnd = item.content { break }
            if let call = item.tool, call.status == .running, call.name != "ToolSearch" { return call }
        }
        return nil
    }

    public var watchingGitHubActions: Bool { currentTool?.watchesGitHubActions == true }

    /// Only surface a link the active GitHub watcher actually reported.
    public var activeRunURL: URL? {
        guard let call = currentTool, call.watchesGitHubActions,
              let match = call.output.suffix(16384).firstMatch(of: #/https://github\.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/actions/runs/[0-9]+\b/#)
        else { return nil }
        return URL(string: String(match.0))
    }

    public var progressLabel: String {
        if phase == .waitingForUser { return "Waiting for you" }
        guard isBusy else { return "Idle" }
        if activity == "Stopping" { return "Stopping" }
        if let call = currentTool {
            if call.watchesGitHubActions { return "Waiting for GitHub Actions" }
            return switch call.kind {
            case .read: "Reading" + call.progressDetail
            case .edit: "Editing" + call.progressDetail
            case .write: "Writing" + call.progressDetail
            case .shell: call.detail.isEmpty ? "Running command" : "Running" + call.progressDetail
            case .search: "Searching" + call.progressDetail
            case .web: "Waiting for web response"
            case .mcp: "Waiting for " + call.name
            case .todo: "Updating steps"
            default: call.title
            }
        }
        if let activity { return activity }
        if let step = currentPlanStep { return step.activeText ?? step.text }
        for item in items.reversed() where item.parentToolID == nil {
            switch item.content {
            case .assistant: return "Writing reply"
            case .thinking: return "Thinking"
            case .tool, .user, .turnEnd: return "Working"
            case .notice: continue
            }
        }
        return "Working"
    }
    public private(set) var phase: AgentPhase = .idle { didSet { publishLiveChange() } }
    public private(set) var approvals: [ApprovalRequest] = [] { didSet { publishLiveChange() } }
    public private(set) var todos: [TodoItem] = []
    private var planUpdatedThisTurn = false
    public var livePlan: [TodoItem] { isBusy && planUpdatedThisTurn ? todos : [] }
    public var currentPlanStep: TodoItem? { livePlan.first { $0.status == .inProgress } }
    public private(set) var context: ContextUsage?
    public private(set) var activity: String? { didSet { publishLiveChange() } }
    public private(set) var turnStartedAt: Date?
    /// The mode the running turn started in, for agents that can't change it mid-turn.
    public private(set) var runningMode: ApprovalMode?
    /// Advances whenever files in the project may have changed.
    public private(set) var changeCount = 0

    public var draft: String {
        get { meta.draft?.text ?? "" }
        set {
            var draft = meta.draft ?? SessionDraft()
            draft.text = newValue
            updateDraft(draft)
        }
    }

    public var draftImages: [ImageAttachment] {
        get { meta.draft?.images ?? [] }
        set {
            var draft = meta.draft ?? SessionDraft()
            draft.images = newValue
            updateDraft(draft)
        }
    }

    public var draftFiles: [MessageContextFile] {
        get { meta.draft?.files ?? [] }
        set {
            var draft = meta.draft ?? SessionDraft()
            draft.files = newValue.isEmpty ? nil : newValue
            updateDraft(draft)
        }
    }

    public var handoffEntries: [ProviderHandoff.Entry] {
        guard meta.needsProviderContext == true else { return [] }
        return ProviderHandoff.entries(history: items, task: meta.agentTask?.prompt)
    }

    public func includeHandoffEntry(_ id: ProviderHandoff.Entry.ID, included: Bool) {
        guard meta.needsProviderContext == true else { return }
        var excluded = meta.excludedHandoffEntries ?? []
        if included { excluded.remove(id) } else { excluded.insert(id) }
        meta.excludedHandoffEntries = excluded.isEmpty ? nil : excluded
        onDraftChange?(self)
    }

    public func skipProviderHandoff() {
        guard meta.needsProviderContext == true else { return }
        meta.needsProviderContext = nil
        meta.excludedHandoffEntries = nil
        onDraftChange?(self)
    }

    /// Called when transcript content or session settings change.
    @ObservationIgnored public var onChange: ((SessionController) -> Void)?
    @ObservationIgnored public var onPhaseChange: ((SessionController) -> Void)?
    /// Draft edits only change metadata; saving them needn't rewrite a long transcript.
    @ObservationIgnored public var onDraftChange: ((SessionController) -> Void)?
    /// Called when a turn ends or the agent starts waiting, for notifications.
    @ObservationIgnored public var onAttentionNeeded: ((SessionController, Attention) -> Void)?
    @ObservationIgnored public var onRateLimit: ((RateLimitSnapshot) -> Void)?
    @ObservationIgnored public var onCapabilities: ((AgentKind, AgentCapabilities) -> Void)?
    @ObservationIgnored public var beforeTurn: ((SessionController, UserInput) async throws -> Void)?
    @ObservationIgnored public var authorizeSharing: ((AgentKind) throws -> Void)?
    @ObservationIgnored public var afterTurn: ((SessionController) async -> Void)?
    /// Resolves inherited preferences without writing them back as an explicit selection.
    @ObservationIgnored public var resolveSettings: ((SessionMeta) -> AgentSettings)?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var completion: Task<Void, Never>?
    @ObservationIgnored private var connectionEpoch = 0

    public enum Attention: Sendable {
        case approvalNeeded
        case turnFinished(TurnSummary.Outcome)
    }

    public nonisolated var id: UUID { sessionID }

    private struct PendingDelta {
        var isThinking: Bool
        var parentToolID: String?
        var text: String
    }

    private nonisolated let sessionID: UUID
    @ObservationIgnored private let makeAgent: AgentFactory
    @ObservationIgnored private var agent: (any AgentSession)?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var itemIndex: [String: Int] = [:]
    @ObservationIgnored private var deltaOrder: [String] = []
    @ObservationIgnored private var deltas: [String: PendingDelta] = [:]
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var transcriptCheckpoint: Task<Void, Never>?
    @ObservationIgnored private var disconnectsWhenIdle = false
    @ObservationIgnored public private(set) var liveRevision: UInt64 = 0
    public let liveID = UUID()
    @ObservationIgnored private var liveWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    @ObservationIgnored private var liveTimeouts: [UUID: Task<Void, Never>] = [:]

    /// Waits for visible changes, including batched partial text, without coupling them to disk checkpoints.
    public func waitForLiveChange(after revision: UInt64, timeout: Duration = .seconds(8)) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return false }
            guard liveRevision == revision else { return true }
            return await withCheckedContinuation { continuation in
                liveWaiters[id] = continuation
                liveTimeouts[id] = Task { [weak self] in
                    do { try await Task.sleep(for: timeout); self?.finishLiveWait(id, changed: false) } catch {}
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishLiveWait(id, changed: false) }
        }
    }

    private func publishLiveChange() {
        liveRevision &+= 1
        for id in Array(liveWaiters.keys) { finishLiveWait(id, changed: true) }
    }

    private func finishLiveWait(_ id: UUID, changed: Bool) {
        liveTimeouts.removeValue(forKey: id)?.cancel()
        liveWaiters.removeValue(forKey: id)?.resume(returning: changed)
    }

    /// Text arrives token by token. Batching it keeps long answers from re-rendering on every
    /// token without any visible lag.
    private static let flushInterval: Duration = .milliseconds(33)
    private static let checkpointInterval: Duration = .seconds(1)

    public init(meta: SessionMeta, items: [TranscriptItem] = [], makeAgent: @escaping AgentFactory) {
        var meta = meta
        meta.mode = meta.mode.supported(by: meta.agent)
        sessionID = meta.id
        self.meta = meta
        self.makeAgent = makeAgent
        self.items = items.map(Self.settled)
        todos = meta.taskPlan ?? []
        for (position, item) in self.items.enumerated() { itemIndex[item.id] = position }
        applyQueuedAgentIfIdle()
    }

    /// Nothing can still be in flight in a transcript loaded from disk.
    private static func settled(_ item: TranscriptItem) -> TranscriptItem {
        guard case .tool(var call) = item.content, call.status == .running else { return item }
        call.status = .cancelled
        var updated = item
        updated.content = .tool(call)
        return updated
    }

    public var isBusy: Bool { phase != .idle }
    public var pendingApproval: ApprovalRequest? { approvals.first }
    public var hasStarted: Bool { !items.isEmpty }
    public func awaitTurnFinalization() async { await completion?.value }

    /// The app mirrors this small record to workspace metadata without changing the transcript.
    public func recordAttention(_ record: SessionAttention) { meta.attention = record }
    public func dismissAttentionEvent(_ event: String) {
        meta.dismissedAttentionEvent = event
        notifyChange()
    }

    // MARK: Actions

    private func updateDraft(_ draft: SessionDraft) {
        let value = draft.isEmpty ? nil : draft
        guard meta.draft != value else { return }
        meta.draft = value
        onDraftChange?(self)
    }

    public func setChatIntent(_ intent: ChatIntent) {
        meta.chatIntent = intent
        onDraftChange?(self)
    }

    public func send(_ input: UserInput, intent: ChatIntent = .build) {
        let fileReferences = input.contextFiles.filter(\.included).map(\.label)
        guard !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !input.images.isEmpty || !fileReferences.isEmpty else { return }
        if !isBusy { applyQueuedAgentIfIdle() }
        do { try authorizeSharing?(meta.agent) }
        catch { addNotice(Notice(level: .error, text: error.localizedDescription)); return }
        if meta.agentTask?.workspace?.status == .applied || meta.agentTask?.workspace?.status == .reviewed {
            meta.agentTask?.workspace?.status = .ready
            meta.agentTask?.workspace?.acceptedChanges = nil
            meta.agentTask?.workspace?.rejectedChanges = nil
        }
        if meta.agentTask?.workspace?.status == .discarded {
            addNotice(Notice(level: .error, text: "This agent's worktree was discarded. Start a new agent for another task."))
            return
        }
        let startsTurn = !isBusy
        let epoch = connectionEpoch
        flushDeltas()
        let excluded = meta.excludedHandoffEntries ?? []
        let selectedHandoff = handoffEntries.filter { !excluded.contains($0.id) }
        let isFirstMessage = !items.contains { if case .user = $0.content { true } else { false } }
        append(TranscriptItem(id: UUID().uuidString, content: .user(text: input.text, images: input.images),
                              fileReferences: fileReferences.isEmpty ? nil : fileReferences))
        if isFirstMessage {
            if meta.agentTask == nil { meta.title = Self.title(from: input.text.isEmpty ? fileReferences.first ?? "" : input.text) }
            else if meta.title == "New session" { meta.title = AgentTaskName.suggested(from: input.text) }
        }
        meta.updatedAt = Date()
        if meta.agent == .codex, !isBusy { runningMode = meta.mode }
        setPhase(.running)
        notifyChange()

        let previousPreparation = preparation
        let sending = Task {
            do {
                if startsTurn { await completion?.value }
                else { await previousPreparation?.value }
                try Task.checkCancellation()
                guard epoch == connectionEpoch else { throw CancellationError() }
                if startsTurn, let beforeTurn { try await beforeTurn(self, input) }
                try Task.checkCancellation()
                guard epoch == connectionEpoch else { throw CancellationError() }
                let agent = try await connectedAgent(refreshSettings: startsTurn)
                try Task.checkCancellation()
                guard epoch == connectionEpoch else { throw CancellationError() }
                let handoff = meta.needsProviderContext == true
                let message = MessageContextFile.applying(to: intent.applying(to: input))
                let outgoing = handoff && !selectedHandoff.isEmpty
                    ? ProviderHandoff.input(message, entries: selectedHandoff) : message
                try authorizeSharing?(meta.agent)
                try await agent.send(outgoing)
                if handoff, epoch == connectionEpoch {
                    meta.needsProviderContext = nil
                    meta.excludedHandoffEntries = nil
                    notifyChange()
                }
            } catch is CancellationError {
                if await agent?.hasActiveTurn() == true { await agent?.interrupt() }
                else {
                    if startsTurn { await afterTurn?(self) }
                    setPhase(.idle)
                }
            } catch {
                // One rejected message doesn't end a turn that is still running.
                let stillRunning = await agent?.hasActiveTurn() ?? false
                if !stillRunning {
                    if startsTurn { await afterTurn?(self) }
                    setPhase(.idle)
                }
                addNotice(Notice(level: .error, text: error.localizedDescription))
            }
        }
        if startsTurn { preparation = sending }
    }

    public func interrupt() {
        preparation?.cancel()
        approvals.removeAll()
        if phase == .waitingForUser { setPhase(.running) }
        activity = "Stopping"
        Task { await agent?.interrupt() }
    }

    public func answer(_ request: ApprovalRequest, with decision: ApprovalDecision) {
        if meta.agentTask?.codeReviewRunID != nil, case .approvePlan = decision {
            answer(request, with: .denyWithFeedback("Keep reviewing the saved diff and report findings without editing the project."))
            return
        }
        if decision != .deny {
            do { try authorizeSharing?(meta.agent) }
            catch { addNotice(Notice(level: .error, text: error.localizedDescription)); return }
        }
        approvals.removeAll { $0.id == request.id }
        if approvals.isEmpty, phase == .waitingForUser { setPhase(.running) }
        switch decision {
        case .approvePlan(let nextMode):
            meta.mode = nextMode ?? .ask
            notifyChange()
        case .denyWithFeedback(let feedback):
            // The user typed this, so it belongs in the conversation they can see.
            append(TranscriptItem(id: UUID().uuidString, content: .user(text: feedback, images: [])))
            notifyChange()
        default:
            break
        }
        Task { await agent?.answer(requestID: request.id, decision: decision) }
    }

    public func update(settings: AgentSettings) {
        var settings = settings
        settings.mode = meta.agentTask?.codeReviewRunID == nil ? settings.mode.supported(by: meta.agent) : .plan
        guard settings != meta.settings else { return }
        meta.settings = settings
        notifyChange()
        let effective = resolveSettings?(meta) ?? settings
        Task { await agent?.update(settings: effective) }
    }

    /// Retains the app conversation, draft and worktree, but never reuses another provider's resume ID.
    @discardableResult public func switchAgent(to kind: AgentKind) -> Bool {
        guard !isBusy, meta.agent != kind, meta.agentTask?.codeReviewRunID == nil,
              meta.agentTask?.workspace?.status != .discarded else { return false }
        disconnect()
        meta.queuedAgent = nil
        if meta.agentTask != nil { meta.agentHandle = ProjectChat.handle(for: meta) }
        meta.previousProviderCostUSD = meta.totalCostUSD
        meta.agent = kind
        meta.mode = meta.mode.supported(by: kind)
        meta.conversationID = nil
        meta.model = nil; meta.effort = nil; meta.serviceTier = nil
        meta.needsProviderContext = hasStarted ? true : nil
        context = nil; todos = []; approvals = []
        if hasStarted {
            append(TranscriptItem(id: UUID().uuidString, content: .notice(Notice(level: .info,
                text: "Switched to \(kind.shortName) in the same workspace."))))
        }
        meta.updatedAt = Date()
        notifyChange()
        return true
    }

    @discardableResult public func requestAgentSwitch(to kind: AgentKind) -> Bool {
        guard meta.agentTask?.codeReviewRunID == nil, meta.agentTask?.workspace?.status != .discarded else { return false }
        if isBusy {
            meta.queuedAgent = kind == meta.agent ? nil : kind
            notifyChange()
            return true
        }
        meta.queuedAgent = nil
        let changed = switchAgent(to: kind)
        if !changed { notifyChange() }
        return true
    }

    public func cancelAgentSwitch() {
        guard meta.queuedAgent != nil else { return }
        meta.queuedAgent = nil
        notifyChange()
    }

    private func applyQueuedAgentIfIdle() {
        guard !isBusy, let next = meta.queuedAgent else { return }
        meta.queuedAgent = nil
        if !switchAgent(to: next) { notifyChange() }
    }

    public func rename(_ title: String) {
        meta.title = title
        notifyChange()
    }

    public func recordVerification(_ record: TaskVerificationRecord) {
        meta.taskVerification = record
        notifyChange()
    }

    public func updateAgentWorkspace(_ workspace: AgentWorkspace) {
        meta.agentTask?.workspace = workspace
        if workspace.status == .discarded { meta.queuedAgent = nil }
        notifyChange()
    }

    public func shutdown() async {
        connectionEpoch += 1
        preparation?.cancel()
        await completion?.value
        eventTask?.cancel()
        await agent?.shutdown()
        agent = nil
        approvals.removeAll()
        setPhase(.idle, appliesQueuedSwitch: false)
        flushDeltas()
        if transcriptCheckpoint != nil { notifyChange() }
    }

    /// Drops the running agent so the next message starts one with fresh credentials.
    public func disconnect() {
        connectionEpoch += 1
        preparation?.cancel()
        reportedModel = nil
        let agent = agent
        self.agent = nil
        eventTask?.cancel()
        eventTask = nil
        flushDeltas()
        if transcriptCheckpoint != nil { notifyChange() }
        Task { await agent?.shutdown() }
    }

    /// Drops the agent as soon as nothing is running, so a busy turn isn't cut off.
    public func disconnectWhenIdle() {
        if isBusy { disconnectsWhenIdle = true } else { disconnect() }
    }

    private func connectedAgent(refreshSettings: Bool) async throws -> any AgentSession {
        if let agent {
            if refreshSettings, let resolveSettings { await agent.update(settings: resolveSettings(meta)) }
            return agent
        }
        let epoch = connectionEpoch
        var launchMeta = meta
        if let resolveSettings { launchMeta.settings = resolveSettings(meta) }
        let agent = try await makeAgent(launchMeta)
        guard epoch == connectionEpoch, !Task.isCancelled else {
            await agent.shutdown()
            throw CancellationError()
        }
        self.agent = agent
        let events = agent.events
        eventTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, self?.connectionEpoch == epoch else { break }
                self?.apply(event)
            }
        }
        return agent
    }

    // MARK: Reducing events

    public func apply(_ event: AgentEvent) {
        switch event {
        case .textDelta(let id, let delta, let parent):
            buffer(id: id, delta: delta, isThinking: false, parent: parent)
            return
        case .thinkingDelta(let id, let delta, let parent):
            buffer(id: id, delta: delta, isThinking: true, parent: parent)
            return
        default:
            flushDeltas()
        }

        switch event {
        case .textDelta, .thinkingDelta:
            break
        case .conversationStarted(let id, let model):
            reportedModel = model
            if meta.conversationID != id {
                meta.conversationID = id
                notifyChange()
            }
        case .conversationLost:
            meta.conversationID = nil
            notifyChange()
        case .phaseChanged(let phase):
            setPhase(phase)
        case .modeChanged(let mode):
            if meta.mode != mode {
                meta.mode = mode
                notifyChange()
            }
        case .modeInForce(let mode):
            runningMode = mode
        case .activity(let activity):
            if activity != self.activity { lastProgressAt = Date() }
            self.activity = activity
        case .textFinished(let id, let text, let parent):
            clearRetryNotice()
            upsert(id: id, parent: parent, content: .assistant(text: text))
        case .itemRetracted(let id):
            removeItem(id: id)
        case .thinkingFinished(let id, let text, let durationMs, let parent):
            upsert(id: id, parent: parent, content: .thinking(text: text, durationMs: durationMs))
        case .tool(let call):
            clearRetryNotice()
            upsert(call)
        case .toolOutput(let id, let delta):
            updateTool(id) { $0.output += delta }
        case .toolFinished(let id, let output, let status, let diff):
            updateTool(id) { call in
                if !output.isEmpty { call.output = output }
                call.status = status
                call.finishedAt = Date()
                if !diff.isEmpty { call.diff = diff }
            }
            // Long turns are saved as they go, not just when they end.
            notifyChange()
        case .approvalRequested(let request):
            approvals.append(request)
            setPhase(.waitingForUser)
            onAttentionNeeded?(self, .approvalNeeded)
        case .approvalCancelled(let id):
            approvals.removeAll { $0.id == id }
            if approvals.isEmpty, phase == .waitingForUser { setPhase(.running) }
        case .todosUpdated(let todos):
            self.todos = todos
            planUpdatedThisTurn = isBusy
            meta.taskPlan = todos
            notifyChange()
        case .notice(let notice):
            addNotice(notice)
        case .contextUsage(let usage):
            context = usage
        case .rateLimit(let snapshot):
            if !disconnectsWhenIdle { onRateLimit?(snapshot) }
        case .capabilities(let capabilities):
            onCapabilities?(meta.agent, capabilities)
        case .filesChanged:
            changeCount += 1
        case .turnFinished(let summary):
            finishTurn(summary)
        case .terminated(let status, let message):
            handleTermination(status: status, message: message)
        }
    }

    private func setPhase(_ phase: AgentPhase, appliesQueuedSwitch: Bool = true) {
        let changed = self.phase != phase
        // The CLI reports `running` again right after an approval, and that must not restart
        // the clock for the turn.
        if phase != .idle, turnStartedAt == nil { turnStartedAt = Date(); lastProgressAt = turnStartedAt }
        if phase == .idle {
            planUpdatedThisTurn = false
            turnStartedAt = nil
            activity = nil
            runningMode = nil
        }
        self.phase = phase
        if phase == .idle, disconnectsWhenIdle {
            disconnectsWhenIdle = false
            disconnect()
        }
        if phase == .idle, appliesQueuedSwitch, meta.queuedAgent != nil {
            // Run after the current event/error handler has recorded its final output.
            Task { [weak self] in self?.applyQueuedAgentIfIdle() }
        }
        if changed { onPhaseChange?(self) }
    }

    private func finishTurn(_ summary: TurnSummary) {
        var summary = summary
        if planUpdatedThisTurn, !todos.isEmpty { summary.steps = todos }
        var usage = summary.usage ?? TurnUsage(agent: meta.agent)
        usage.conversationID = meta.conversationID
        usage.model = reportedModel ?? (resolveSettings?(meta) ?? meta.settings).model
        for index in usage.models.indices where usage.models[index].model == nil { usage.models[index].model = usage.model }
        summary.usage = usage
        clearRetryNotice()
        // A stopped or failed turn won't report on its open tools again. After a completed one they
        // are background work that really is still running, such as a sub-agent or a server.
        if summary.outcome != .completed { closeOpenTools() }
        append(TranscriptItem(id: UUID().uuidString, content: .turnEnd(summary)))
        if let cost = summary.totalCostUSD { meta.totalCostUSD = (meta.previousProviderCostUSD ?? 0) + cost }
        meta.updatedAt = Date()
        changeCount += 1
        notifyChange()
        onAttentionNeeded?(self, .turnFinished(summary.outcome))
        completion = Task { await afterTurn?(self) }
    }

    private func handleTermination(status: Int32, message: String?) {
        approvals.removeAll()
        agent = nil
        eventTask = nil
        clearRetryNotice()
        let wasRunningCommand = items.contains { $0.tool?.status == .running && $0.tool?.kind == .shell }
        closeOpenTools()
        let lastLine = message?.split(separator: "\n").last.map(String.init)
        var text = "The agent stopped unexpectedly (exit \(status))"
        if let lastLine { text += ": \(lastLine)" }
        if wasRunningCommand { text += ". A command it started may still be running." }
        addNotice(Notice(level: .error, text: text))
        setPhase(.idle)
        notifyChange()
    }

    private func closeOpenTools() {
        for item in items {
            if let call = item.tool, !call.status.isFinished {
                updateTool(call.id) {
                    $0.status = .cancelled
                    $0.finishedAt = Date()
                }
            }
        }
    }

    private func append(_ item: TranscriptItem) {
        itemIndex[item.id] = items.count
        items.append(item)
        scheduleTranscriptCheckpoint()
    }

    private func upsert(id: String, parent: String?, content: TranscriptItem.Content) {
        if let position = itemIndex[id] {
            items[position].content = content
            scheduleTranscriptCheckpoint()
        } else {
            append(TranscriptItem(id: id, parentToolID: parent, content: content))
        }
    }

    private func upsert(_ call: ToolCall) {
        guard let position = itemIndex[call.id], case .tool(let existing) = items[position].content else {
            append(TranscriptItem(id: call.id, parentToolID: call.parentID, content: .tool(call)))
            return
        }
        var merged = call
        merged.startedAt = existing.startedAt
        merged.output = existing.output
        merged.status = existing.status
        merged.finishedAt = existing.finishedAt
        if merged.diff.isEmpty { merged.diff = existing.diff }
        items[position].content = .tool(merged)
        scheduleTranscriptCheckpoint()
    }

    private func updateTool(_ id: String, _ change: (inout ToolCall) -> Void) {
        guard let position = itemIndex[id], case .tool(var call) = items[position].content else { return }
        change(&call)
        items[position].content = .tool(call)
        scheduleTranscriptCheckpoint()
    }

    private func removeItem(id: String) {
        guard let position = itemIndex[id] else { return }
        items.remove(at: position)
        itemIndex.removeAll(keepingCapacity: true)
        for (position, item) in items.enumerated() { itemIndex[item.id] = position }
        scheduleTranscriptCheckpoint()
    }

    private func addNotice(_ notice: Notice) {
        if let key = notice.key,
            let position = items.lastIndex(where: {
                if case .notice(let existing) = $0.content { existing.key == key } else { false }
            })
        {
            items[position].content = .notice(notice)
            scheduleTranscriptCheckpoint()
        } else {
            append(TranscriptItem(id: UUID().uuidString, content: .notice(notice)))
        }
    }

    private func clearRetryNotice() {
        guard
            let item = items.last(where: {
                if case .notice(let notice) = $0.content { notice.key == "retry" } else { false }
            })
        else { return }
        removeItem(id: item.id)
    }

    // MARK: Delta batching

    /// Checkpoint continuous output at a bounded rate, even when no tool or turn finishes.
    /// Later edits share the existing deadline so a busy stream cannot postpone recovery.
    private func scheduleTranscriptCheckpoint() {
        guard transcriptCheckpoint == nil else { return }
        transcriptCheckpoint = Task { [weak self] in
            try? await Task.sleep(for: Self.checkpointInterval)
            guard !Task.isCancelled, let self else { return }
            self.flushDeltas()
            self.notifyChange()
        }
    }

    private func notifyChange() {
        transcriptCheckpoint?.cancel()
        transcriptCheckpoint = nil
        onChange?(self)
    }

    private func buffer(id: String, delta: String, isThinking: Bool, parent: String?) {
        if deltas[id] == nil {
            deltas[id] = PendingDelta(isThinking: isThinking, parentToolID: parent, text: delta)
            deltaOrder.append(id)
        } else {
            deltas[id]?.text += delta
        }
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            self?.flushDeltas()
        }
    }

    /// Applies buffered text. Also runs before any other event, so order is preserved.
    public func flushDeltas() {
        flushScheduled = false
        guard !deltaOrder.isEmpty else { return }
        for id in deltaOrder {
            guard let pending = deltas[id] else { continue }
            if let position = itemIndex[id] {
                switch items[position].content {
                case .assistant(let text):
                    items[position].content = .assistant(text: text + pending.text)
                    scheduleTranscriptCheckpoint()
                case .thinking(let text, let durationMs):
                    items[position].content = .thinking(text: text + pending.text, durationMs: durationMs)
                    scheduleTranscriptCheckpoint()
                default:
                    break
                }
            } else {
                let content: TranscriptItem.Content =
                    pending.isThinking
                    ? .thinking(text: pending.text, durationMs: nil) : .assistant(text: pending.text)
                append(TranscriptItem(id: id, parentToolID: pending.parentToolID, content: content))
            }
        }
        deltas.removeAll(keepingCapacity: true)
        deltaOrder.removeAll(keepingCapacity: true)
    }

    private static func title(from text: String) -> String {
        let line = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? "New session"
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 60 ? String(trimmed.prefix(60)) + "…" : trimmed
    }
}

private extension ToolCall {
    var watchesGitHubActions: Bool {
        kind == .shell && (detail.contains("gh run watch") || detail.contains("gh pr checks") && detail.contains("--watch"))
    }
}
