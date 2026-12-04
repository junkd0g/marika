import AppKit
import MarikaCore
import Observation

/// App-wide state: projects, sessions, and what the installed agents can do.
@MainActor
@Observable
final class AppModel {
    typealias ProjectTab = ProjectPanel
    let updates = AppUpdates()
    let pocket: PocketWorkspace
    let signIns = Dictionary(uniqueKeysWithValues: AgentKind.availableProviders.map { ($0, AgentSignIn()) })

    @ObservationIgnored let folderAccess = ProjectFolderAccess()
    private(set) var workspace = Workspace()
    private(set) var controllers: [UUID: SessionController] = [:]
    private(set) var statuses: [AgentKind: AgentStatus] = [:]
    private(set) var capabilities: [AgentKind: AgentCapabilities] = [:]
    private(set) var rateLimits: [AgentKind: RateLimitSnapshot] = [:]
    var isReady = false
    private(set) var isRefreshingAgents = false
    var showsWelcome = false
    var welcomeAgent: AgentKind = .claude
    private(set) var hasAnthropicAPIKey = false
    private(set) var workspaceLoadFailed = false
    var storageError: String?
    var storageRecoveryNotice: String?

    var selectedSessionID: UUID? {
        didSet {
            if let projectID = selectedSession?.projectID { workspace.rememberProject(projectID) }
            else { workspace.selectedProjectID = nil }
            if oldValue != selectedSessionID { scheduleSave() }
        }
    }
    var showsSpaceEditor = false
    var editingSpaceID: UUID?
    var spaceEditorProjectID: UUID?
    var showsProjectSidebar = true
    var showsInspector = true {
        didSet {
            if let id = selectedSession?.projectID, let index = workspace.projects.firstIndex(where: { $0.id == id }) {
                var saved = workspace.projects[index].layout ?? ProjectLayout()
                saved.showsInspector = showsInspector
                workspace.projects[index].layout = saved
            }
            scheduleSave()
        }
    }
    var composerFocusRequest = UUID()
    var focusedPanels: [UUID: ProjectPanel] = [:]
    var projectTabs: [UUID: ProjectTab] = [:] {
        didSet {
            for (id, tab) in projectTabs where oldValue[id] != tab {
                focusedPanels[id] = tab
                guard let index = workspace.projects.firstIndex(where: { $0.id == id }) else { continue }
                var layout = workspace.projects[index].layout ?? ProjectLayout()
                layout.openTab(tab)
                workspace.projects[index].layout = layout
            }
            scheduleSave()
        }
    }
    var projectRuntimeTools: [UUID: ProjectRuntimeTools] = [:]
    var editors: [UUID: CodeWorkspace] = [:]
    @ObservationIgnored var editorRestorations: [UUID: [String: Task<Void, Never>]] = [:]
    var designs: [UUID: DesignWorkspace] = [:]
    var designCanvases: [UUID: DesignCanvasModel] = [:]
    var repositoryEditors: [UUID: [String: CodeWorkspace]] = [:]
    var experienceProjectID: UUID?
    var experienceSection = "Recovery"
    var checkpointRecords: [UUID: [CodeCheckpoint]] = [:]
    var activeCheckpoints: [UUID: UUID] = [:]
    var debugCommands: [UUID: String] = [:]
    var debugErrors: [UUID: String] = [:]
    @ObservationIgnored lazy var checkpointService = Checkpoints(directory: store.root.appendingPathComponent("checkpoints"))
    var projectSettingsID: UUID?
    var mcpAccounts = MCPAccounts()
    var projectSettingsSection = "Setup"

    func openProjectSettings(_ project: Project, section: String = "Setup") {
        projectSettingsSection = section
        projectSettingsID = project.id
    }
    var runningSchedules = false
    @ObservationIgnored var workflowTasks: [UUID: Task<Void, Never>] = [:]
    var workflowTicketSelection: UUID?
    @ObservationIgnored var workflowServer: BrowserBridgeServer?
    @ObservationIgnored var workflowServerGeneration = UUID()
    var workflowEndpoint: String?
    var workflowServerError: String?
    @ObservationIgnored var launchingJobs: Set<UUID> = []
    var visibleChatSessionIDs: Set<UUID> = []
    @ObservationIgnored var scheduler: Task<Void, Never>?
    var agentLaunchProjectID: UUID?
    var spaceNoteSelections: [UUID: UUID] = [:]
    var spaceNoteArchives: [UUID: Bool] = [:]
    var spaceTicketSelections: [UUID: UUID] = [:]
    var attentionScopeAllSpaces = false
    var attentionFilter = "All updates"
    var launchingTickets: Set<UUID> = []
    var acceptingTickets: Set<UUID> = []
    @ObservationIgnored var publishingTicketPRs: Set<UUID> = []
    @ObservationIgnored var agentTicketWrites: [AgentTicketSource: Task<SpaceTicket, Error>] = [:]
    @ObservationIgnored var ticketNavigation: (() -> Void)?
    var selectedAgentTaskIDs: [UUID: UUID] = [:]
    @ObservationIgnored var synthesizingComparisons: Set<UUID> = []
    var researchSections: [UUID: String] = [:]
    var selectedResearchIDs: [UUID: UUID] = [:]
    var taskVerifications: [UUID: TaskVerificationWorkspace] = [:]
    var taskQueueProjectID: UUID?
    var taskActivityProjectID: UUID?
    var isShuttingDown = false
    @ObservationIgnored var runningTaskQueues = false
    @ObservationIgnored var previewRecoveryTargets: [UUID: (pageID: UUID, address: URL)] = [:]
    var previewProjectID: UUID?
    var reviewAgentID: UUID?
    var taskCompletionID: UUID?
    @ObservationIgnored var taskCompletionAction: (() -> Void)?
    var agentReviews: [UUID: AgentReviewWorkspace] = [:]
    var showsProjectSearch = false
    var showsChatHistorySearch = false
    var chatHistoryFocus: ChatHistoryFocus?
    var showsCommandPalette = false
    @ObservationIgnored var preparingDesignImports: Set<UUID> = []
    @ObservationIgnored var pendingPaletteAction: (() -> Void)?
    @ObservationIgnored private var launchingAgents: Set<UUID> = []
    var launchingAgentIDs: Set<UUID> { launchingAgents }
    @ObservationIgnored private(set) var launchingProjects: [UUID: UUID] = [:]
    #if DEBUG
        @ObservationIgnored var agentFactoryOverride: SessionController.AgentFactory?
        @ObservationIgnored var completionOverride: String?
        @ObservationIgnored var agentStatusOverride: [AgentKind: AgentStatus]?
        @ObservationIgnored var signInOpenOverride: ((URL) -> Bool)?
    #endif

    func browser(for project: Project) -> BrowserWorkspace {
        if let existing = projectRuntimeTools[project.id]?.browser { return existing }
        let browser = BrowserWorkspace(root: project.url, address: project.previewAddress, identifier: project.id)
        if let saved = project.layout { browser.restore(saved) }
        browser.onStateChange = { [weak self] in self?.scheduleSave() }
        browser.onPresent = { [weak self] in
            guard let self else { return }
            self.projectTabs[project.id] = .browser
            if self.selectedSession?.projectID != project.id { self.openProject(project, tab: .browser) }
        }
        browser.onNavigate = { [weak self] address in
            guard let self, let index = self.workspace.projects.firstIndex(where: { $0.id == project.id }) else { return }
            self.workspace.projects[index].previewAddress = address
            self.scheduleSave()
        }
        browser.onFeedback = { [weak self] text, data in
            guard let self else { return }
            await self.attachBrowserFeedback(text, image: data, project: project)
        }
        browser.onAgentTool = { [weak self] caller, request in
            guard let self else { return BrowserTools.text("Marika is closing.", error: true) }
            return await self.performAgentTool(request, callerID: caller, projectID: project.id)
        }
        browser.onAgentEvidence = { [weak self] sessionID, action, url, image in
            await self?.recordBrowserEvidence(projectID: project.id, sessionID: sessionID, action: action, url: url, image: image)
        }
        runtimeTools(for: project.id).browser = browser
        return browser
    }

    func hasAgentCapacity(projectID: UUID) -> Bool {
        let active = controllers.values.filter { $0.meta.projectID == projectID && $0.meta.agentTask != nil && $0.isBusy }.count
        let reserved = launchingProjects.values.filter { $0 == projectID }.count
        return active + reserved < AgentTaskPolicy.maxConcurrent
    }

    @discardableResult
    func launchAgent(in project: Project, agent: AgentKind, settings: AgentSettings, prompt: String,
                     parentSessionID: UUID? = nil, isolated: Bool = true, name: String? = nil, queueID: UUID? = nil, sessionID: UUID = UUID(), ticketLaunch: TicketAgentLaunch? = nil, designImportID: UUID? = nil, images: [ImageAttachment] = [], modelWorkflow: ModelWorkflow? = nil, sharedWorkspace: AgentWorkspace? = nil, automationRunID: UUID? = nil) async throws -> SessionController {
        #if MARIKA_APP_STORE
        try requireStoreSharing(for: agent)
        #endif
        if let ticketLaunch {
            guard !launchingTickets.contains(ticketLaunch.ticketID), !acceptingTickets.contains(ticketLaunch.ticketID) else { throw TicketWorkError("This ticket is already starting or accepting work.") }
            try validateTicketLaunch(ticketLaunch, projectID: project.id)
            launchingTickets.insert(ticketLaunch.ticketID)
        }
        defer { if let ticketLaunch { launchingTickets.remove(ticketLaunch.ticketID) } }
        let task = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { throw AgentError.launchFailed("Describe what this agent should do.") }
        guard task.count <= 32_000 else { throw AgentError.launchFailed("Keep the agent task under 32,000 characters.") }
        if let ticketLaunch, !task.hasPrefix(ticketLaunch.prompt) { throw TicketWorkError("The ticket context is missing. Start work again from the ticket.") }
        let taskName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard taskName.count <= 80 else { throw AgentError.launchFailed("Keep the agent name under 80 characters.") }
        guard self.project(id: project.id) != nil else { throw AgentError.launchFailed("This project was removed.") }
        let parent = parentSessionID.flatMap { id in workspace.sessions.first { $0.id == id } }
        if parentSessionID != nil, parent == nil { throw AgentError.launchFailed("The parent chat was closed.") }
        guard hasAgentCapacity(projectID: project.id) else {
            throw AgentError.launchFailed("Four agents are already working in this project. Wait for one to finish or stop it first.")
        }
        try AgentTaskPolicy.validateLaunch(in: project.id, parent: parent, sessions: workspace.sessions,
            active: Set(controllers.values.filter(\.isBusy).map(\.id)).union(launchingAgents))
        guard !workspace.sessions.contains(where: { $0.id == sessionID }) else { throw AgentError.launchFailed("This agent chat already exists.") }
        var meta = SessionMeta(id: sessionID, projectID: project.id, agent: agent,
                               agentTask: AgentTask(prompt: task, parentSessionID: parentSessionID))
        meta.title = taskName.isEmpty ? AgentTaskName.suggested(from: task) : taskName
        meta.settings = settings
        meta.agentTask?.queueID = queueID
        meta.agentTask?.ticketID = ticketLaunch?.ticketID
        meta.agentTask?.designImportID = designImportID
        meta.agentTask?.automationRunID = automationRunID
        let workflow = modelWorkflow ?? meta.modelWorkflow
        meta.agentTask?.modelWorkflowID = workflow.rawValue
        // A launched agent always gets a new chat; reusing an empty chat could replace a draft.
        launchingAgents.insert(meta.id)
        launchingProjects[meta.id] = project.id
        defer { launchingAgents.remove(meta.id); launchingProjects[meta.id] = nil }
        if isolated { meta.agentTask?.workspace = try await worktreeService.create(for: project.url, id: meta.id) }
        if let sharedWorkspace { meta.agentTask?.workspace = sharedWorkspace }
        if sharedWorkspace == nil, let workspace = meta.agentTask?.workspace, let command = project.tools?.setupCommand, !command.isEmpty {
            do { try await ProjectSetup.run(command: command, directory: URL(fileURLWithPath: workspace.workingPath), environment: gitEnvironment) }
            catch {
                try? await worktreeService.discard(workspace, project: project.url)
                throw error
            }
        }
        guard !Task.isCancelled, !isShuttingDown, self.project(id: project.id) != nil else {
            if sharedWorkspace == nil, let workspace = meta.agentTask?.workspace { try? await worktreeService.discard(workspace, project: project.url) }
            throw AgentError.launchFailed("Agent setup was cancelled or the project was removed.")
        }
        var previousTicketStatus: SpaceTicket.Status?
        do {
            if let ticketLaunch { try validateTicketLaunch(ticketLaunch, projectID: project.id) }
            workspace.sessions.append(meta)
            scheduleSave()
            await open(meta.id)
            guard let controller = controllers[meta.id] else { throw AgentError.launchFailed("Couldn't create the agent chat.") }
            if let ticketLaunch {
                try validateTicketLaunch(ticketLaunch, projectID: project.id)
                previousTicketStatus = ticketLocation(ticketLaunch.ticketID)?.ticket.status
                try attachTicketWork(ticketLaunch, session: controller.meta)
                guard await save() else { throw TicketWorkError("Couldn't save the ticket link. No agent was started.") }
                try validateTicketLaunch(ticketLaunch, projectID: project.id)
            }
            try Task.checkCancellation()
            guard !isShuttingDown else { throw CancellationError() }
            if let designImportID {
                guard self.project(id: project.id)?.designImport?.id == designImportID,
                      self.project(id: project.id)?.designImport?.status == .running else { throw CancellationError() }
            }
            controller.send(UserInput(text: task, images: images))
            return controller
        } catch {
            if let ticketLaunch {
                rollbackTicketWork(ticketLaunch.ticketID, sessionID: meta.id, previousStatus: previousTicketStatus)
            }
            deleteSession(meta.id)
            if sharedWorkspace == nil, let workspace = meta.agentTask?.workspace { try? await worktreeService.discard(workspace, project: project.url) }
            throw error
        }
    }

    func openAgentChat(_ id: UUID) {
        guard let meta = workspace.sessions.first(where: { $0.id == id }) else { return }
        showsWelcome = false
        if let index = workspace.spaces.firstIndex(where: { $0.id == project(for: meta)?.spaceID }) { workspace.spaces[index].section = .projects }
        chatHistoryFocus = nil
        if meta.agentTask == nil { rememberProjectConversation(meta) }
        rememberChat(meta)
        selectedSessionID = id
        projectTabs[meta.projectID] = .conversation
        composerFocusRequest = UUID()
    }

    func updateAgentWorkspace(_ workspace: AgentWorkspace, sessionID: UUID) {
        if let controller = controllers[sessionID] { controller.updateAgentWorkspace(workspace) }
        else if let index = self.workspace.sessions.firstIndex(where: { $0.id == sessionID }) { self.workspace.sessions[index].agentTask?.workspace = workspace }
        scheduleSave()
    }

    @ObservationIgnored let store: Store

    init(store: Store? = nil, pocketScope: String? = nil) {
        self.pocket = PocketWorkspace(scope: pocketScope)
        if let store { self.store = store; return }
        #if DEBUG
            if let path = DebugFixtureSettings.value("MARIKA_DATA") {
                self.store = Store(root: URL(fileURLWithPath: path))
                return
            }
        #endif
        self.store = Store()
    }
    @ObservationIgnored private var shellEnvironment: [String: String] = [:]
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored var dirtyTranscripts: Set<UUID> = []
    @ObservationIgnored var unreadableTranscripts: Set<UUID> = []
    @ObservationIgnored var activeSave: (id: UUID, task: Task<Bool, Never>)?
    @ObservationIgnored private var lastAgentRefresh: Date?

    // MARK: Startup

    func bootstrap(headless: Bool = false) async {
        guard !isReady else { return }
        do {
            workspace = try await store.loadWorkspace()
            workspaceLoadFailed = false
            storageError = nil
            await collectRecoveryNotices()
        } catch {
            workspaceLoadFailed = true
            storageError = error.localizedDescription
            isReady = true
            return
        }
        #if MARIKA_APP_STORE
        workspace.preferences.defaultAgent = .codex
        let missing = workspace.projects.indices.flatMap { folderAccess.restore(&workspace.projects[$0]) }
        if !missing.isEmpty {
            storageRecoveryNotice = "Choose Open Project or Attach Folder to restore access to these folders:\n" + missing.joined(separator: "\n")
        }
        #endif
        for project in workspace.projects { projectTabs[project.id] = project.layout?.panel ?? .conversation }
        if let project = workspace.preferredProject(in: workspace.selectedSpace.id) { openProject(project, showProject: false) }
        if workspace.preferences.welcomeCompleted == nil {
            workspace.preferences.welcomeCompleted = !workspace.projects.isEmpty || workspace.spaces.count > 1
        }
        showsWelcome = workspace.preferences.welcomeCompleted == false
        welcomeAgent = workspace.preferences.defaultAgent
        shellEnvironment = await captureEnvironment()
        if !headless, let ids = UserDefaults.standard.stringArray(forKey: "PocketPendingSharedProjects") {
            let allowed = ids.compactMap(UUID.init(uuidString:)).filter { id in workspace.projects.contains { $0.id == id } }
            if !allowed.isEmpty {
                var settings = PocketSettings(); settings.enabled = true; settings.projectIDs = allowed
                workspace.preferences.pocket = settings
                UserDefaults.standard.removeObject(forKey: "PocketPendingSharedProjects")
                scheduleSave()
            }
        }
        recoverTaskQueues()
        isReady = true
        await recoverWorkflows()
        await pocket.start(model: self)
        await refreshAgents()
        startScheduler()
    }

    /// Re-reads what each agent's CLI reports. Runs at launch and whenever the app regains
    /// focus, which is how a sign-in finished in Terminal gets noticed.
    func refreshAgents(force: Bool = false) async {
        #if DEBUG
            if let agentStatusOverride {
                statuses = agentStatusOverride
                for agent in AgentKind.availableProviders { signIns[agent]?.update(status: statuses[agent] ?? AgentStatus()) }
                return
            }
            // Documentation captures use fixture conversations, not the local CLI account.
            if ProcessInfo.processInfo.environment["MARIKA_DEMO"] == "1" { return }
        #endif
        guard isReady, !isRefreshingAgents else { return }
        // Switching windows shouldn't start processes every time, but a sign-in in progress should
        // be noticed quickly when the user comes back.
        let allReady = AgentKind.availableProviders.allSatisfy { statuses[$0]?.readiness == .ready }
        if !force, let last = lastAgentRefresh, Date().timeIntervalSince(last) < (allReady ? 60 : 8) { return }
        lastAgentRefresh = Date()
        isRefreshingAgents = true
        defer { isRefreshingAgents = false }
        // Installing a CLI can change the login shell's PATH after Marika was opened.
        if force { shellEnvironment = await captureEnvironment() }
        await withTaskGroup(of: Void.self) { group in
            for agent in AgentKind.availableProviders {
                group.addTask { await self.refresh(agent) }
            }
        }
    }

    private func refresh(_ agent: AgentKind) async {
        defer { signIns[agent]?.update(status: statuses[agent] ?? AgentStatus()) }
        let environment = environment(for: agent)
        guard let executable = locate(agent, in: environment) else {
            statuses[agent] = AgentStatus(readiness: .notInstalled)
            return
        }
        switch agent {
        case .claude:
            async let status = ClaudeCLI.status(executable: executable, environment: environment)
            async let found = ClaudeCLI.capabilities(executable: executable, environment: environment)
            var resolved = await status
            let reported = await found
            resolved.version = reported?.version
            noteAccount(resolved, for: .claude)
            statuses[.claude] = resolved
            if let reported { capabilities[.claude] = reported }
        case .codex:
            let probe = await CodexCLI.probe(executable: executable, environment: environment)
            noteAccount(probe.status, for: .codex)
            statuses[.codex] = probe.status
            if let reported = probe.capabilities { capabilities[.codex] = reported }
            if let usage = probe.rateLimit { rateLimits[.codex] = usage }
        case .gemini:
            let probe = await GeminiCLI.probe(executable: executable, environment: environment)
            statuses[.gemini] = probe.status
            capabilities[.gemini] = probe.capabilities
        }
    }

    /// A running agent keeps the credentials it started with, so a new account needs a new process.
    private func noteAccount(_ status: AgentStatus, for agent: AgentKind) {
        guard let previous = statuses[agent], previous.readiness == .ready, status.readiness == .ready,
            previous.account != status.account || previous.plan != status.plan
        else { return }
        rateLimits[agent] = nil
        for controller in controllers.values where controller.meta.agent == agent {
            controller.disconnectWhenIdle()
        }
    }

    private func locate(_ agent: AgentKind, in environment: [String: String]) -> URL? {
        #if MARIKA_APP_STORE
        guard agent == .codex else { return nil }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Codex.app/Contents/MacOS/codex")
        #else
        // Launch Services knows where the desktop app is, wherever the user put it.
        let bundles = agent == .codex ? NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.openai.codex") : []
        return AgentLocator.locate(agent, in: environment, appBundles: bundles)
        #endif
    }

    private func captureEnvironment() async -> [String: String] {
        #if MARIKA_APP_STORE
        let directory = store.root.appendingPathComponent("codex", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Codex.app/Contents/MacOS").path
        return ["HOME": NSHomeDirectory(), "CODEX_HOME": directory.path, "PATH": helpers + ":/usr/bin:/bin:/usr/sbin:/sbin",
                "TMPDIR": FileManager.default.temporaryDirectory.path, "LANG": "en_US.UTF-8"]
        #else
        return await ShellEnvironment.capture()
        #endif
    }

    private func environment(for agent: AgentKind) -> [String: String] {
        switch agent {
        case .claude:
            let billing = workspace.preferences.claudeBilling
            let key = billing == .apiKey ? Keychain.read(account: Keychain.anthropicAPIKey) : nil
            if billing == .apiKey { hasAnthropicAPIKey = key != nil }
            return ClaudeCLI.environment(base: shellEnvironment, billing: billing, apiKey: key)
        case .codex, .gemini:
            return shellEnvironment
        }
    }

    var gitEnvironment: [String: String] { shellEnvironment }

    func completeCode(project: Project, path: String, text: String, offset: Int) async throws -> String {
        #if DEBUG
            if let completionOverride { return completionOverride }
        #endif
        let selected = selectedSession
        let kind = selected?.agent ?? workspace.preferences.defaultAgent
        if kind == .gemini, project.runtime != nil {
            throw AgentError.launchFailed("Gemini suggestions are available in local projects.")
        }
        #if MARIKA_APP_STORE
        try requireStoreSharing(for: kind)
        #endif
        let environment = environment(for: kind)
        if kind == .claude, workspace.preferences.claudeBilling == .apiKey, environment["ANTHROPIC_API_KEY"] == nil {
            throw AgentError.launchFailed("Add your configured Claude API key in Settings before requesting suggestions.")
        }
        guard let executable = locate(kind, in: environment) else { throw AgentError.launchFailed("Install \(kind.shortName) to request suggestions.") }
        if kind == .claude { try confirmProjectConfig(for: project, workingDirectory: project.editorURL) }
        if kind == .gemini { try confirmProjectConfig(for: project, workingDirectory: project.editorURL, agent: kind) }
        var launch = AgentLaunch(executable: executable, environment: environment, workingDirectory: project.editorURL,
            settings: modelSettings(AgentSettings(mode: .plan), for: kind, workflow: .completion))
        launch.projectInstructions = "You provide brief code insertion suggestions. Never call tools or modify files."
        let agent = agentSession(kind, launch: launch)
        return try await CodeCompletion.request(agent: agent, prompt: CodeCompletion.prompt(path: path, text: text, offset: offset))
    }

    // MARK: Projects

    var selectedSpace: ProjectSpace { workspace.selectedSpace }
    var spaceProjects: [Project] { workspace.projects(in: selectedSpace.id) }

    func selectSpace(_ id: UUID) {
        guard workspace.activateSpace(id) else { return }
        showsWelcome = false
        chatHistoryFocus = nil
        if let project = workspace.preferredProject(in: id) { openProject(project, showProject: false) }
        else { selectedSessionID = nil }
        scheduleSave()
    }

    func selectAdjacentSpace(_ offset: Int) {
        guard workspace.spaces.count > 1, let index = workspace.spaces.firstIndex(where: { $0.id == selectedSpace.id }) else { return }
        let next = (index + offset % workspace.spaces.count + workspace.spaces.count) % workspace.spaces.count
        selectSpace(workspace.spaces[next].id)
    }

    func showSpaceEditor(_ id: UUID? = nil, movingProjectID: UUID? = nil) {
        editingSpaceID = id
        spaceEditorProjectID = movingProjectID
        showsSpaceEditor = true
    }

    @discardableResult
    func saveSpace(_ id: UUID?, name: String, color: ProjectSpaceColor, symbol: String) -> Bool {
        if let id {
            guard workspace.editSpace(id, name: name, color: color, symbol: symbol) else { return false }
        } else {
            guard let space = workspace.createSpace(name: name, color: color, symbol: symbol) else { return false }
            if let projectID = spaceEditorProjectID { workspace.moveProject(projectID, to: space.id) }
            selectSpace(space.id)
        }
        scheduleSave()
        return true
    }

    @discardableResult
    func moveProject(_ id: UUID, toSpace spaceID: UUID) -> Bool {
        let movingSelection = selectedProject?.id == id
        let currentSpace = selectedSpace.id
        guard workspace.moveProject(id, to: spaceID) else { return false }
        if movingSelection { selectSpace(currentSpace) }
        scheduleSave()
        return true
    }

    func deleteSpace(_ id: UUID, movingProjectsTo destinationID: UUID) {
        guard workspace.deleteSpace(id, movingProjectsTo: destinationID) else { return }
        selectSpace(workspace.selectedSpace.id)
        scheduleSave()
    }

    func reorderSpace(_ id: UUID, offset: Int) {
        if workspace.reorderSpace(id, offset: offset) { scheduleSave() }
    }

    func updateProject(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let index = workspace.projects.firstIndex(where: { $0.id == id }) else { return }
        change(&workspace.projects[index])
        scheduleSave()
    }

    func project(id: UUID) -> Project? {
        workspace.projects.first { $0.id == id }
    }

    func project(for session: SessionMeta) -> Project? {
        project(id: session.projectID)
    }

    var selectedSession: SessionMeta? {
        selectedSessionID.flatMap { id in workspace.sessions.first { $0.id == id } }
    }

    func presentProjectSpace(_ id: UUID?) {
        if let index = workspace.spaces.firstIndex(where: { $0.id == id }) { workspace.spaces[index].section = .projects }
    }

    func rememberProjectConversation(_ conversation: SessionMeta) {
        guard conversation.agentTask == nil,
            let index = workspace.projects.firstIndex(where: { $0.id == conversation.projectID }),
            workspace.projects[index].conversationSessionID != conversation.id else { return }
        workspace.projects[index].conversationSessionID = conversation.id
        scheduleSave()
    }

    func rememberChat(_ session: SessionMeta) {
        guard let index = workspace.projects.firstIndex(where: { $0.id == session.projectID }),
            workspace.projects[index].chatSessionID != session.id else { return }
        workspace.projects[index].chatSessionID = session.id
        scheduleSave()
    }

    func sessions(in project: Project) -> [SessionMeta] {
        workspace.sessions.filter { $0.projectID == project.id }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func chooseProject() {
        let destination = selectedSpace
        let picker = ProjectFolderPicker(workspace: workspace, destination: destination)
        guard let url = picker.choose() else { return }
        addProject(at: url, in: destination.id)
    }

    func addProject(at url: URL) {
        addProject(at: url, in: selectedSpace.id)
    }

    private func addProject(at url: URL, in spaceID: UUID) {
        guard workspace.spaces.contains(where: { $0.id == spaceID }) else { return }
        if workspace.projects.isEmpty && workspace.spaces.count == 1 { showsWelcome = true }
        let path = FilePath.resolved(url.path)
        let bookmark: Data?
        do { bookmark = try folderAccess.authorize(url) }
        catch { NSAlert(error: error).runModal(); return }
        if let index = workspace.projects.firstIndex(where: { $0.spaceID == spaceID && FilePath.resolved($0.path) == path }) {
            if let bookmark { workspace.projects[index].rememberFolderBookmark(bookmark, path: path); scheduleSave() }
            let existing = workspace.projects[index]
            openProject(existing)
            return
        }
        var project = Project(path: path)
        if let bookmark { project.rememberFolderBookmark(bookmark, path: path) }
        project.spaceID = spaceID
        workspace.projects.append(project)
        workspace.projects.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        presentProjectSpace(spaceID)
        newSession(in: project)
    }

    /// The agent can load hooks and MCP servers before its first tool request.
    private func confirmProjectConfig(for project: Project, workingDirectory: URL, agent: AgentKind = .claude) throws {
        var found = try ProjectConfigTrust.snapshot(from: workingDirectory, for: agent)
        for root in project.repositoryURLs where root != workingDirectory {
            found.merge(try ProjectConfigTrust.snapshot(from: root, for: agent)) { current, _ in current }
        }
        let accepted = agent == .gemini ? project.acceptedGeminiConfigDigests : project.acceptedConfigDigests
        let unseen = ProjectConfigTrust.changedFiles(in: found, accepted: accepted)
        guard !unseen.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = "Do you trust “\(project.name)”?"
        alert.informativeText = """
            This folder has \(agent.shortName) configuration, which can run its own code when a session starts, \
            such as hooks and MCP servers:

            \(unseen.joined(separator: "\n"))

            Only continue with projects from sources you trust.
            """
        alert.addButton(withTitle: "Trust and Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else {
            throw AgentError.launchFailed("Not started, because you didn't trust this project's configuration.")
        }
        if let index = workspace.projects.firstIndex(where: { $0.id == project.id }) {
            if agent == .gemini { workspace.projects[index].acceptedGeminiConfigDigests = found }
            else {
                workspace.projects[index].acceptedConfigDigests = found
                workspace.projects[index].acceptedConfigFiles = nil
            }
            scheduleSave()
        }
    }

    func removeProject(_ project: Project) {
        Task {
            if !(await confirmClosingEditors(Array(repositoryEditors[project.id]?.values ?? [:].values))) { return }
            guard self.project(id: project.id) != nil else { return }
            let runningWorkflows = (self.project(id: project.id)?.workflowRuns ?? []).compactMap { workflowTasks[$0.id] }
            runningWorkflows.forEach { $0.cancel() }
            for task in runningWorkflows { await task.value }
            for session in sessions(in: project) { deleteSession(session.id) }
            workspace.projects.removeAll { $0.id == project.id }
            workspace.normalizeSpaces()
            let tools = projectRuntimeTools.removeValue(forKey: project.id)
            editorRestorations.removeValue(forKey: project.id)?.values.forEach { $0.cancel() }
            previewRecoveryTargets[project.id] = nil
            debugCommands[project.id] = nil
            debugErrors[project.id] = nil
            editors[project.id] = nil
            designs[project.id] = nil
            designCanvases[project.id] = nil
            repositoryEditors[project.id] = nil
            projectTabs[project.id] = nil
            if selectedSession == nil { selectSpace(selectedSpace.id) }
            scheduleSave()
            await tools?.shutdown()
            await configureWorkflowWebhooks()
            folderAccess.releaseUnused(in: workspace.projects)
        }
    }

    func revealProject(_ project: Project) {
        NSWorkspace.shared.activateFileViewerSelecting([project.url])
    }

    // MARK: Sessions

    @discardableResult
    func newSession(in project: Project, agent: AgentKind? = nil) -> SessionMeta {
        // Reuse an untouched session rather than piling up empty ones.
        if let empty = sessions(in: project).first(where: { $0.agentTask == nil && $0.conversationID == nil && !$0.hasDraft && isUntouched($0.id) }) {
            selectedSessionID = empty.id
            rememberProjectConversation(empty)
            rememberChat(empty)
            projectTabs[project.id] = .conversation
            return empty
        }
        let preferences = workspace.preferences
        let meta = SessionMeta(
            projectID: project.id, agent: agent ?? preferences.defaultAgent, mode: preferences.defaultMode)
        workspace.sessions.append(meta)
        rememberProjectConversation(meta)
        rememberChat(meta)
        selectedSessionID = meta.id
        projectTabs[project.id] = .conversation
        scheduleSave()
        return meta
    }

    func newSessionInCurrentProject() {
        openSpaceSection(.projects)
        if let project = selectedSession.flatMap(project(for:)) ?? spaceProjects.first {
            newSession(in: project)
        } else {
            chooseProject()
        }
    }

    func prepareStarter(_ starter: SessionStarter, for id: UUID) {
        guard let controller = controllers[id], !controller.hasStarted, !controller.meta.hasDraft else { return }
        controller.draft = starter.prompt
        composerFocusRequest = UUID()
    }

    private func isUntouched(_ id: UUID) -> Bool {
        if let controller = controllers[id] { return !controller.hasStarted }
        return workspace.sessions.first { $0.id == id }?.title == "New session"
    }

    /// Switch providers without replacing the conversation or its isolated worktree.
    func setAgent(_ agent: AgentKind, for id: UUID) {
        if let controller = controllers[id] { controller.requestAgentSwitch(to: agent) }
        else {
            Task {
                await open(id)
                controllers[id]?.requestAgentSwitch(to: agent)
            }
        }
    }

    func open(_ id: UUID) async {
        guard controllers[id] == nil, workspace.sessions.contains(where: { $0.id == id }) else { return }
        let items: [TranscriptItem]
        do {
            items = try await store.loadTranscript(id)
            unreadableTranscripts.remove(id)
            await collectRecoveryNotices()
        } catch {
            unreadableTranscripts.insert(id)
            storageError = error.localizedDescription
            return
        }
        // The session may have been deleted or switched agents while its transcript loaded.
        guard controllers[id] == nil, let meta = workspace.sessions.first(where: { $0.id == id }) else { return }
        let controller = SessionController(meta: meta, items: items) { [weak self] meta in
            guard let self else { throw AgentError.launchFailed("Marika is shutting down.") }
            return try await self.makeAgent(for: meta)
        }
        controller.onChange = { [weak self] in self?.sessionChanged($0) }
        controller.onPhaseChange = { [weak self] in
            self?.syncTicketWork($0, phaseChanged: true)
            self?.syncAttention($0)
        }
        controller.onDraftChange = { [weak self] in self?.sessionChanged($0, transcriptChanged: false) }
        controller.onAttentionNeeded = { [weak self] in self?.attentionNeeded($0, $1) }
        controller.onRateLimit = { [weak self] in self?.rateLimits[$0.agent] = $0 }
        controller.onCapabilities = { [weak self] agent, reported in
            if !reported.models.isEmpty { self?.capabilities[agent] = reported }
        }
        controller.beforeTurn = { [weak self] session, input in try await self?.prepareTurn(session, input: input) }
        #if MARIKA_APP_STORE
        controller.authorizeSharing = { [weak self] kind in
            guard let self else { throw CancellationError() }
            try requireStoreSharing(for: kind)
        }
        #endif
        controller.afterTurn = { [weak self] session in await self?.completeTurn(session) }
        controller.resolveSettings = { [weak self] meta in
            guard let self else { return meta.settings }
            return modelSettings(meta.settings, for: meta.agent, workflow: workspace.modelWorkflow(for: meta))
        }
        controllers[id] = controller
        if controller.meta != meta { sessionChanged(controller) }
        if project(for: meta)?.chatReadDates?[id.uuidString] == nil { markChatRead(id) }
    }

    private func makeAgent(for meta: SessionMeta) async throws -> any AgentSession {
        #if DEBUG
            if let agentFactoryOverride { return try await agentFactoryOverride(meta) }
        #endif
        guard let project = project(for: meta) else { throw AgentError.launchFailed("This project was removed.") }
        if meta.agent == .gemini, project.runtime != nil {
            throw AgentError.launchFailed("Gemini currently runs in local projects. Choose another agent for this remote workspace.")
        }
        guard FileManager.default.fileExists(atPath: project.path) else {
            throw AgentError.launchFailed("\(project.path) no longer exists.")
        }
        let environment = environment(for: meta.agent)
        guard let executable = locate(meta.agent, in: environment) ?? (project.runtime == nil ? nil : URL(fileURLWithPath: "/usr/bin/" + meta.agent.executableName)) else {
            throw AgentError.launchFailed(
                "The \(meta.agent.executableName) command isn't installed. Open Settings to set up \(meta.agent.shortName).")
        }
        // Without a key the CLI would quietly fall back to the signed-in plan.
        if project.runtime == nil, meta.agent == .claude, workspace.preferences.claudeBilling == .apiKey, environment["ANTHROPIC_API_KEY"] == nil {
            throw AgentError.launchFailed("Billing is set to API key, but no key is saved. Add one in Settings.")
        }
        let workingDirectory = meta.agentTask?.designImportID.map(DesignImportSources.workingDirectory)
            ?? meta.agentTask?.workspace.map { URL(fileURLWithPath: $0.workingPath) } ?? project.url
        if meta.agent == .claude, project.runtime == nil, meta.agentTask?.designImportID == nil { try confirmProjectConfig(for: project, workingDirectory: workingDirectory) }
        let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("MarikaBrowserMCP")
        let browserConfig: BrowserMCPConfiguration?
        if meta.agentTask?.designImportID == nil, project.runtime == nil, let helper, FileManager.default.isExecutableFile(atPath: helper.path) {
            browserConfig = try await browser(for: project).agentConfiguration(executable: helper, sessionID: meta.id)
        } else { browserConfig = nil }
        var launch = AgentLaunch(
            executable: executable, environment: environment, workingDirectory: workingDirectory,
            conversationID: meta.conversationID, settings: meta.settings, browser: browserConfig)
        if meta.agent == .gemini, meta.agentTask?.designImportID == nil {
            launch.preflight = { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.confirmGeminiConfig(projectID: project.id, workingDirectory: workingDirectory)
            }
        }
        if meta.agentTask?.designImportID != nil {
            launch.settings.mode = .plan
            launch.projectInstructions = DesignImportPrompt.instructions
            return agentSession(meta.agent, launch: launch)
        }
        launch.runtime = project.runtime
        if let tools = project.tools {
            launch.projectInstructions = tools.instructions
            let servers = try ProjectMCP.resolved(ProjectMCP.servers(tools.mcpConfig), environment: environment)
            let authorized = try await mcpAccounts.authorize(servers, projectID: project.id, environment: launch.environment)
            launch.projectMCP = authorized.servers
            launch.environment = authorized.environment
        }
        launch.projectInstructions += "\n" + (project.knowledge?.instructions ?? "")
        if browserConfig != nil { launch.projectInstructions += "\n" + AgentTaskTools.ticketInstructions + "\n" + DesignTools.instructions }
        // Isolated workers must not edit another repository's live checkout.
        if meta.agentTask?.workspace == nil {
            launch.additionalDirectories = (project.repositoryPaths ?? []).map { URL(fileURLWithPath: $0) }
        }
        if !launch.additionalDirectories.isEmpty {
            launch.projectInstructions += "\nThis workspace also contains these repositories. Inspect them when the task crosses repository boundaries:\n" + launch.additionalDirectories.map(\.path).joined(separator: "\n")
        }
        return agentSession(meta.agent, launch: launch)
    }

    private func confirmGeminiConfig(projectID: UUID, workingDirectory: URL) throws {
        guard let project = project(id: projectID) else { throw AgentError.launchFailed("This project was removed.") }
        try confirmProjectConfig(for: project, workingDirectory: workingDirectory, agent: .gemini)
    }

    private func agentSession(_ kind: AgentKind, launch: AgentLaunch) -> any AgentSession {
        switch kind {
        case .claude: return ClaudeSession(launch: launch)
        case .codex: return CodexSession(launch: launch)
        case .gemini: return GeminiSession(launch: launch)
        }
    }

    func deleteSession(_ id: UUID) {
        unreadableTranscripts.remove(id)
        if let meta = workspace.sessions.first(where: { $0.id == id }) { projectRuntimeTools[meta.projectID]?.browser?.closeAgentConnection(id) }
        if let controller = controllers.removeValue(forKey: id) { controller.disconnect() }
        workspace.sessions.removeAll { $0.id == id }
        if selectedSessionID == id {
            let projectIDs = Set(spaceProjects.map(\.id))
            selectedSessionID = workspace.sessions.filter { projectIDs.contains($0.projectID) }.max { $0.updatedAt < $1.updatedAt }?.id
        }
        Task { await store.deleteTranscript(id) }
        scheduleSave()
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        controllers[id]?.rename(trimmed)
        if let index = workspace.sessions.firstIndex(where: { $0.id == id }) { workspace.sessions[index].title = trimmed }
        scheduleSave()
    }

    private func sessionChanged(_ controller: SessionController, transcriptChanged: Bool = true) {
        guard controllers[controller.id] === controller,
            let index = workspace.sessions.firstIndex(where: { $0.id == controller.id })
        else { return }
        workspace.sessions[index] = controller.meta
        syncAttention(controller)
        syncTicketWork(controller)
        if visibleChatSessionIDs.contains(controller.id), NSApp.isActive {
            markChatRead(controller.id)
        }
        if transcriptChanged { dirtyTranscripts.insert(controller.id) }
        scheduleSave()
    }

    // MARK: Attention

    private func attentionNeeded(_ controller: SessionController, _ attention: SessionController.Attention) {
        if case .turnFinished(.completed) = attention,
           let project = project(id: controller.meta.projectID),
           let scan = project.scans?.last(where: { $0.agentSessionID == controller.id && $0.analysis == nil }),
           let reply = controller.items.reversed().prefix(while: { item in
               if case .user = item.content { return false }
               return true
           }).first(where: { item in
               if case .assistant = item.content { return item.parentToolID == nil && item.date >= scan.date }
               return false
           }), case .assistant(let text) = reply.content {
            updateProject(project.id) { current in
                if let index = current.scans?.firstIndex(where: { $0.id == scan.id }) {
                    current.scans?[index].analysis = text
                }
            }
        }
        updateDockBadge()
        let kind: TaskActivity.Kind
        switch attention {
        case .approvalNeeded: kind = .approval
        case .turnFinished(.completed): kind = .completed
        case .turnFinished(.failed): kind = .failed
        case .turnFinished(.interrupted): kind = .stopped
        }
        let turnID = controller.items.last(where: { if case .user = $0.content { return $0.parentToolID == nil }; return false })?.id ?? "turn"
        let eventID = controller.id.uuidString + "." + (kind == .approval ? controller.pendingApproval?.id ?? turnID : turnID) + "." + kind.rawValue
        recordTaskActivity(TaskActivity(id: eventID, sessionID: controller.id, kind: kind, taskTitle: controller.meta.title), projectID: controller.meta.projectID)
        if case .turnFinished = attention { Task { await runTaskQueues() } }
        guard !NSApp.isActive else { return }
        switch attention {
        case .approvalNeeded:
            notify(title: "Needs your approval", body: controller.meta.title, projectID: controller.meta.projectID, eventID: eventID)
        case .turnFinished(.completed):
            notify(title: "Finished", body: controller.meta.title, projectID: controller.meta.projectID, eventID: eventID)
        case .turnFinished(.failed):
            notify(title: "Stopped with an error", body: controller.meta.title, projectID: controller.meta.projectID, eventID: eventID)
        case .turnFinished(.interrupted):
            break
        }
    }

    // MARK: Accounts

    /// Runs the agent's own sign-in in Terminal. The whole flow belongs to the official CLI, so
    /// Marika never sees a password or token.
    func signIn(_ agent: AgentKind) {
        lastAgentRefresh = nil
        #if MARIKA_APP_STORE
        if agent == .codex, let executable = locate(agent, in: shellEnvironment) {
            signIns[agent]?.startBundledCodex(executable: executable, environment: shellEnvironment,
                open: { NSWorkspace.shared.open($0) }, refresh: { [weak self] in await self?.refreshAgents(force: true) })
        }
        return
        #else
        signIns[agent]?.start(agent: agent, executable: statuses[agent]?.executable, previousStatus: statuses[agent], open: { command in
            #if DEBUG
                if let signInOpenOverride { return signInOpenOverride(command) }
            #endif
            return NSWorkspace.shared.open(command)
        }, verify: { [weak self] in
            guard let self else { return .checking }
            while isRefreshingAgents {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return .checking }
            }
            guard !Task.isCancelled else { return .checking }
            #if DEBUG
                if agentStatusOverride != nil {
                    await refreshAgents(force: true)
                    return statuses[agent]?.readiness ?? .checking
                }
            #endif
            isRefreshingAgents = true
            defer { isRefreshingAgents = false }
            shellEnvironment = await captureEnvironment()
            await refresh(agent)
            return statuses[agent]?.readiness ?? .checking
        })
        #endif
    }

    func setClaudeBilling(_ billing: ClaudeBilling) {
        guard workspace.preferences.claudeBilling != billing else { return }
        signIns[.claude]?.stopWaiting()
        workspace.preferences.claudeBilling = billing
        scheduleSave()
        // Running sessions hold the old credentials in their environment.
        for controller in controllers.values where controller.meta.agent == .claude { controller.disconnectWhenIdle() }
        Task { await refresh(.claude) }
    }

    func setAnthropicAPIKey(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AgentError.launchFailed("Enter an API key before saving.") }
        guard Keychain.write(key, account: Keychain.anthropicAPIKey) else {
            throw AgentError.launchFailed("Couldn't save your API key to Keychain. Unlock your Keychain and try again.")
        }
        hasAnthropicAPIKey = true
        for controller in controllers.values where controller.meta.agent == .claude { controller.disconnectWhenIdle() }
    }

    func setPreferences(_ change: (inout Preferences) -> Void) {
        change(&workspace.preferences)
        scheduleSave()
    }


}

extension AppModel {
    @discardableResult func editSpaceContent<Result>(_ edit: (inout Workspace) throws -> Result) rethrows -> Result {
        var updated = workspace
        let result = try edit(&updated)
        workspace = updated
        scheduleSave()
        return result
    }
}
