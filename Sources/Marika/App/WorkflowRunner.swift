import AppKit
import CryptoKit
import Darwin
import MarikaCore
import UniformTypeIdentifiers

@MainActor
enum WorkflowRunner {
    struct Profile: Codable {
        let projectID: UUID
        var projectPath: String
        var projectName: String
        var workflows: [AutomationWorkflow]
        var setupCommand: String?
        var pocketPort: UInt16?
        var pocketHost: String?
    }

    static var requested: Bool { CommandLine.arguments.dropFirst().first == "--workflow-runner" }

    static func export(_ project: Project) throws {
        guard project.runtime == nil, let workflows = project.workflows, !workflows.isEmpty else {
            throw AgentError.launchFailed("Save a workflow in a local Git project first.")
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "marika-workflow-runner.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let profile = Profile(projectID: project.id, projectPath: project.path, projectName: project.name,
                              workflows: workflows, setupCommand: project.tools?.setupCommand)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: url, options: .atomic)
    }

    static func run() async throws -> Int32 {
        let args = Array(CommandLine.arguments.dropFirst())
        let pairing = args.count == 4 && args[3] == "--pair-pocket"
        guard args.count == 3 || pairing || (args.count == 5 && args[3] == "--run-now"),
              args[1].hasPrefix("/"), args[2].hasPrefix("/") else {
            throw AgentError.launchFailed("Usage: Marika --workflow-runner /path/profile.json /path/state [--run-now WORKFLOW_UUID | --pair-pocket]")
        }
        let profile = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        guard profile.projectPath.hasPrefix("/"), !profile.workflows.isEmpty,
              Set(profile.workflows.map(\.id)).count == profile.workflows.count else {
            throw AgentError.launchFailed("The runner profile needs a local project and distinct saved workflows.")
        }
        for workflow in profile.workflows { try workflow.validate() }
        guard profile.pocketPort.map({ $0 > 1024 }) != false,
              profile.pocketHost.map(PocketServer.isLocalAddress) != false else {
            throw AgentError.launchFailed("Use a private IPv4 address and a port from 1025 to 65535 for local Pocket access.")
        }
        let state = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let projectLocation = URL(fileURLWithPath: profile.projectPath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let appData = Store.defaultRoot.resolvingSymlinksInPath().path
        guard state.path != "/", state.path != appData, !state.path.hasPrefix(appData + "/"),
              state.path != projectLocation.path, !state.path.hasPrefix(projectLocation.path + "/"),
              FileManager.default.fileExists(atPath: projectLocation.path) else {
            throw AgentError.launchFailed("Use a dedicated state directory outside the project and desktop workspace.")
        }
        let head = try await Command.run(URL(fileURLWithPath: "/usr/bin/git"), ["rev-parse", "--verify", "HEAD"],
                                         workingDirectory: projectLocation)
        guard head.succeeded else { throw AgentError.launchFailed("The workflow runner needs a Git project with an initial commit.") }
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = Darwin.open(state.appendingPathComponent(".runner.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw AgentError.launchFailed("Could not open the workflow runner state lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw AgentError.launchFailed("A runner already uses this state directory.") }

        let store = Store(root: state)
        var workspace = try await store.loadWorkspace()
        if workspace.projects.isEmpty {
            workspace.projects = [Project(id: profile.projectID, path: projectLocation.path, name: profile.projectName)]
        }
        guard workspace.projects.count == 1, workspace.projects[0].id == profile.projectID,
              workspace.projects[0].path == projectLocation.path else {
            throw AgentError.launchFailed("This state directory belongs to another runner profile.")
        }
        let prior = workspace.projects[0].workflows ?? []
        workspace.projects[0].workflows = try profile.workflows.map { definition in
            var updated = definition
            if definition.scheduleEnabled {
                let previous = prior.first { $0.id == definition.id && $0.cron == definition.cron && $0.timeZoneID == definition.timeZoneID }
                updated.nextRun = try previous?.nextRun ?? definition.next(after: Date())
            } else { updated.nextRun = nil }
            return updated
        }
        var tools = workspace.projects[0].tools ?? ProjectTools()
        tools.setupCommand = profile.setupCommand ?? ""
        workspace.projects[0].tools = tools
        try await store.save(workspace)

        let pocketScope = "runner-" + SHA256.hash(data: Data(state.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let model = AppModel(store: store, pocketScope: pocketScope)
        model.pocket.port = profile.pocketPort ?? 8769
        model.pocket.host = profile.pocketHost ?? ""
        await model.bootstrap(headless: true)
        guard !model.workspaceLoadFailed else { throw AgentError.launchFailed("Could not load the workflow runner profile.") }

        if pairing {
            let relay = ProcessInfo.processInfo.environment["MARIKA_RUNNER_RELAY_URL"]
            model.setPreferences {
                var settings = $0.pocket ?? PocketSettings()
                settings.enabled = true
                settings.projectIDs = [profile.projectID]
                settings.connectionMode = relay == nil ? (settings.connectionMode ?? .local) : .internet
                $0.pocket = settings
            }
            if let relay {
                let key = readLine() ?? ""
                guard !key.isEmpty else { throw AgentError.launchFailed("Provide the new relay access key on stdin.") }
                await model.pocket.configureRelay(url: relay, accessKey: key, model: model)
            } else { await model.pocket.pair(model: model) }
            guard let link = try model.pocket.pairing?.link(), await model.save() else {
                throw AgentError.launchFailed(model.pocket.error ?? "Could not start Pocket pairing.")
            }
            FileHandle.standardOutput.write(Data(("Open in Pocket within five minutes:\n" + link.absoluteString + "\n").utf8))
        }

        if args.count == 5 {
            guard let workflowID = UUID(uuidString: args[4]) else { throw AgentError.launchFailed("Provide a workflow UUID.") }
            model.scheduler?.cancel()
            let runID = try await model.startWorkflow(workflowID, projectID: profile.projectID, trigger: "Runner")
            while let task = model.workflowTasks[runID] { await task.value }
            let status = model.workflowRun(runID, projectID: profile.projectID)?.status ?? .failed
            print(runID.uuidString + " " + status.rawValue)
            guard await model.shutdown() else { return 1 }
            return status == .completed ? 0 : 1
        }

        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let signals = [SIGINT, SIGTERM].map { number in
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                Task { @MainActor in
                    let saved = await model.shutdown()
                    exit(saved ? 0 : 1)
                }
            }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        print("Workflow runner ready for " + profile.projectName)
        while !Task.isCancelled { try await Task.sleep(for: .seconds(60)) }
        return await model.shutdown() ? 0 : 1
    }
}
