import AppKit
import MarikaCore
import Observation

/// One workspace and one set of running services for every window in the app.
@MainActor
@Observable
final class MarikaSharedState {
    @ObservationIgnored let windows = WorkspaceWindows()
    @ObservationIgnored let store: Store
    let updates = AppUpdates()
    let pocket: PocketWorkspace
    let remoteSpaces: RemoteSpaces
    let signIns = Dictionary(uniqueKeysWithValues: AgentKind.availableProviders.map { ($0, AgentSignIn()) })
    @ObservationIgnored let folderAccess = ProjectFolderAccess()
    var workspace = Workspace()
    var toolAgentRuns: [UUID: ToolAgentRun] = [:]
    var controllers: [UUID: SessionController] = [:]
    var statuses: [AgentKind: AgentStatus] = [:]
    var capabilities: [AgentKind: AgentCapabilities] = [:]
    var rateLimits: [AgentKind: RateLimitSnapshot] = [:]
    var isReady = false
    var isRefreshingAgents = false
    var hasAnthropicAPIKey = false
    var workspaceLoadFailed = false
    var storageError: String?
    var storageRecoveryNotice: String?
    var projectRuntimeTools: [UUID: ProjectRuntimeTools] = [:]
    var editors: [UUID: CodeWorkspace] = [:]
    @ObservationIgnored var editorRestorations: [UUID: [String: Task<Void, Never>]] = [:]
    var designs: [UUID: DesignWorkspace] = [:]
    var designCanvases: [UUID: DesignCanvasModel] = [:]
    var repositoryEditors: [UUID: [String: CodeWorkspace]] = [:]
    var checkpointRecords: [UUID: [CodeCheckpoint]] = [:]
    var activeCheckpoints: [UUID: UUID] = [:]
    var debugCommands: [UUID: String] = [:]
    var debugErrors: [UUID: String] = [:]
    @ObservationIgnored lazy var checkpointService = Checkpoints(directory: store.root.appendingPathComponent("checkpoints"))
    var mcpAccounts = MCPAccounts()
    var runningSchedules = false
    @ObservationIgnored var workflowTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var workflowServer: BrowserBridgeServer?
    @ObservationIgnored var workflowServerGeneration = UUID()
    var workflowEndpoint: String?
    var workflowServerError: String?
    @ObservationIgnored var launchingJobs: Set<UUID> = []
    @ObservationIgnored var scheduler: Task<Void, Never>?
    var launchingTickets: Set<UUID> = []
    var acceptingTickets: Set<UUID> = []
    @ObservationIgnored var publishingTicketPRs: Set<UUID> = []
    @ObservationIgnored var agentTicketWrites: [AgentTicketSource: Task<SpaceTicket, Error>] = [:]
    @ObservationIgnored var synthesizingComparisons: Set<UUID> = []
    var taskVerifications: [UUID: TaskVerificationWorkspace] = [:]
    var isShuttingDown = false
    @ObservationIgnored var runningTaskQueues = false
    @ObservationIgnored var runningCodeReviews = false
    @ObservationIgnored var previewRecoveryTargets: [UUID: (pageID: UUID, address: URL)] = [:]
    var agentReviews: [UUID: AgentReviewWorkspace] = [:]
    @ObservationIgnored var preparingDesignImports: Set<UUID> = []
    @ObservationIgnored var launchingAgents: Set<UUID> = []
    @ObservationIgnored var launchingProjects: [UUID: UUID] = [:]
    @ObservationIgnored var shellEnvironment: [String: String] = [:]
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored var dirtyTranscripts: Set<UUID> = []
    @ObservationIgnored var unreadableTranscripts: Set<UUID> = []
    @ObservationIgnored var activeSave: (id: UUID, task: Task<Bool, Never>)?
    @ObservationIgnored var lastAgentRefresh: Date?
    #if DEBUG
        @ObservationIgnored var agentFactoryOverride: SessionController.AgentFactory?
        @ObservationIgnored var completionOverride: String?
        @ObservationIgnored var agentStatusOverride: [AgentKind: AgentStatus]?
        @ObservationIgnored var signInOpenOverride: ((URL) -> Bool)?
    #endif

    init(store: Store?, pocketScope: String?) {
        pocket = PocketWorkspace(scope: pocketScope)
        remoteSpaces = RemoteSpaces(scope: pocketScope)
        if let store {
            self.store = store
        } else {
            #if DEBUG
            if let path = DebugFixtureSettings.value("MARIKA_DATA") {
                self.store = Store(root: URL(fileURLWithPath: path))
                return
            }
            #endif
            self.store = Store()
        }
    }
}
