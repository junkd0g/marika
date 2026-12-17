import AppKit
import MarikaCore
import Observation

@MainActor @Observable final class IPhoneAppWorkspace {
    let service: IPhoneBuildService
    var settings: IPhoneAppSettings
    var projects: [XcodeProject] = []
    var schemes: [String] = []
    var simulators: [DeviceTarget] = []
    var toolchain = ""
    var error: String?
    var progress = ""
    var refreshing = false
    var busy = false
    var result: IPhoneBuildResult?
    var operation: Task<IPhoneBuildResult, Error>?

    init(root: URL, environment: [String: String], settings: IPhoneAppSettings, service: IPhoneBuildService? = nil) {
        self.service = service ?? IPhoneBuildService(root: root, environment: environment)
        self.settings = settings
    }

    func refresh() async {
        guard !refreshing, !busy else { return }
        refreshing = true; error = nil
        defer { refreshing = false }
        do {
            projects = try await service.projects()
            if !projects.contains(where: { $0.path == settings.projectPath }) { settings.projectPath = projects.first?.path ?? "" }
            toolchain = try await service.checkToolchain()
            simulators = try await service.simulators()
            if !simulators.contains(where: { $0.identifier == settings.simulatorID }) { settings.simulatorID = simulators.first?.identifier ?? "" }
            try await loadSchemes()
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    func loadSchemes() async throws {
        let path = settings.projectPath
        guard !path.isEmpty else { schemes = []; settings.scheme = ""; return }
        let values = try await service.schemes(project: XcodeProject(path: path))
        guard settings.projectPath == path else { return }
        schemes = values
        if !values.contains(settings.scheme) { settings.scheme = values.first ?? "" }
    }

    func create(name: String, bundleID: String) async throws {
        let project = try await service.create(name: name, bundleID: bundleID)
        settings.projectPath = project.path; settings.scheme = name
        await refresh()
    }

    @discardableResult
    func perform(_ action: IPhoneBuildAction, authorizeDevice: @escaping @Sendable () async throws -> Void = {}) async throws -> IPhoneBuildResult {
        guard !busy, !refreshing else { throw AgentError.launchFailed("Wait for the current iPhone operation to finish.") }
        busy = true; error = nil; result = nil; progress = "Preparing \(action.rawValue.lowercased())…"
        let current = settings
        let service = service
        let task = Task { [weak self] in
            try await service.execute(project: XcodeProject(path: current.projectPath), scheme: current.scheme,
                                      simulatorID: current.simulatorID, action: action, authorizeDevice: authorizeDevice) { [weak self] message in
                Task { @MainActor in self?.progress = message }
            }
        }
        operation = task
        defer { busy = false; progress = ""; operation = nil }
        do {
            let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            result = value
            return value
        } catch {
            self.error = error is CancellationError ? "Operation cancelled." : error.localizedDescription
            throw error
        }
    }
}

extension AppModel {
    func iPhoneApp(for project: Project, root: URL? = nil) -> IPhoneAppWorkspace {
        let directory = (root ?? project.editorURL).resolvingSymlinksInPath()
        let tools = runtimeTools(for: project.id)
        if let workspace = tools.iPhoneApps[directory.path] { return workspace }
        let workspace = IPhoneAppWorkspace(root: directory, environment: toolEnvironment,
                                           settings: directory == project.editorURL.resolvingSymlinksInPath() ? project.iPhoneApp ?? IPhoneAppSettings() : IPhoneAppSettings())
        tools.iPhoneApps[directory.path] = workspace
        return workspace
    }

    func showIPhoneSimulator(_ identifier: String, project: Project) async {
        let workspace = devices(for: project)
        await workspace.refresh()
        selectDevice("iOS:" + identifier, project: project)
        await workspace.capture()
        openProject(project, tab: .devices)
    }

    func performIPhoneTool(_ name: String, args: JSONValue, caller: SessionMeta, project: Project) async throws -> JSONValue {
        guard project.runtime == nil else { throw AgentError.launchFailed("iPhone builds require a local macOS project with Xcode.") }
        let root = caller.agentTask?.workspace.map { URL(fileURLWithPath: $0.workingPath) } ?? project.editorURL
        let workspace = iPhoneApp(for: project, root: root)
        if name == "ios_project_info" {
            await workspace.refresh()
            if let error = workspace.error { throw AgentError.launchFailed(error) }
            let value: JSONValue = ["xcode": .string(workspace.toolchain), "projects": .array(workspace.projects.map { .string($0.path) }),
                                    "selectedProject": .string(workspace.settings.projectPath), "schemes": .array(workspace.schemes.map(JSONValue.string)),
                                    "simulators": .array(workspace.simulators.map { ["id": .string($0.identifier), "name": .string($0.name)] })]
            return BrowserTools.text(String(decoding: try value.serialized(), as: UTF8.self))
        }
        guard caller.mode != .plan else { throw AgentError.launchFailed("Creating, building and running iPhone apps is unavailable in read-only mode.") }
        if name == "ios_create_app" {
            try await workspace.create(name: args["name"]?.string ?? "", bundleID: args["bundleID"]?.string ?? "")
            return BrowserTools.text("Created native SwiftUI app at \(root.path)/\(workspace.settings.projectPath). Includes a shared scheme, model tests and UI test. Use ios_build to build or test.")
        }
        guard !workspace.busy, !workspace.refreshing else { throw AgentError.launchFailed("An iPhone operation is already running.") }
        guard let action = ["build": IPhoneBuildAction.build, "test": .test, "run": .run][args["action"]?.string ?? "build"] else {
            throw AgentError.launchFailed("Choose build, test or run.")
        }
        let simulatorID = args["simulatorID"]?.string ?? workspace.settings.simulatorID
        let access = self.project(id: project.id)?.deviceSettings
        if action != .build {
            guard access?.agentAccess == true, access?.selectedID == "iOS:" + simulatorID else {
                throw AgentError.launchFailed("Select this iPhone simulator in Devices and enable Agent access before running tests or installing an app.")
            }
        }
        workspace.settings.projectPath = args["projectPath"]?.string ?? workspace.settings.projectPath
        workspace.settings.scheme = args["scheme"]?.string ?? workspace.settings.scheme
        workspace.settings.simulatorID = simulatorID
        let result = try await workspace.perform(action) { [weak self] in
            if action != .build {
                try await MainActor.run {
                    guard let self, self.project(id: project.id)?.deviceSettings == access,
                          self.workspace.sessions.contains(where: { $0.id == caller.id && $0.mode != .plan }) else {
                        throw AgentError.launchFailed("Device access was revoked before the iPhone operation completed.")
                    }
                }
            }
        }
        return BrowserTools.text((result.succeeded ? "Succeeded" : "Failed") + "\n" + (result.appPath.map { "App: \($0)\n" } ?? "") +
                                 (result.resultPath.map { "Test results: \($0)\n" } ?? "") + String(result.output.suffix(60_000)), error: !result.succeeded)
    }
}
