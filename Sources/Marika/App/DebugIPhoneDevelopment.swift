#if DEBUG
import Foundation
import MarikaCore

extension DebugDriver {
    static func iPhoneDevelopment(_ model: AppModel, phase: String) async throws {
        guard let project = model.selectedProject else { throw DriverError("Open a fixture project") }
        if phase == "live" {
            guard let simulatorID = ProcessInfo.processInfo.environment["MARIKA_IPHONE_SMOKE_SIMULATOR"] else { throw DriverError("Choose an explicit test simulator") }
            let workspace = model.iPhoneApp(for: project)
            await workspace.refresh()
            workspace.settings.simulatorID = simulatorID
            let result = try await workspace.perform(.run)
            guard result.succeeded else { throw DriverError("Live app build failed: " + result.output.suffix(4000)) }
            await model.showIPhoneSimulator(simulatorID, project: project)
            guard model.project(id: project.id)?.deviceSettings?.agentAccess != true,
                  model.devices(for: project).frame != nil else { throw DriverError("Live simulator preview failed or granted access unexpectedly") }
            log("Native iPhone app built and launched through Marika; embedded preview captured with agent access off")
            return
        }
        if phase == "empty" {
            let root = project.editorURL
            let service = IPhoneBuildService(root: root, environment: [:], cache: root.appendingPathComponent("cache")) { tool, args, _, _ in
                let output: String
                if args.contains("-version") { output = "Xcode fixture\nBuild version fixture" }
                else if args.contains("devices") { output = #"{"devices":{"iOS-18":[{"udid":"fixture","name":"iPhone Simulator","state":"Booted","isAvailable":true}]}}"# }
                else if args.contains("-list") { output = #"{"project":{"schemes":["Pocket"]}}"# }
                else if args.contains("-showBuildSettings") {
                    try FileManager.default.createDirectory(at: root.appendingPathComponent("Pocket.app"), withIntermediateDirectories: true)
                    let value: JSONValue = [["buildSettings": ["WRAPPER_EXTENSION": "app", "PLATFORM_NAME": "iphonesimulator", "TARGET_BUILD_DIR": .string(root.path), "FULL_PRODUCT_NAME": "Pocket.app", "PRODUCT_BUNDLE_IDENTIFIER": "com.example.Pocket"]]]
                    output = String(decoding: try value.serialized(), as: UTF8.self)
                } else { output = tool == "xcodebuild" ? "** BUILD SUCCEEDED **" : "Launched fixture" }
                return CommandResult(status: 0, stdout: Data(output.utf8), stderr: Data(), timedOut: false)
            }
            let workspace = IPhoneAppWorkspace(root: root, environment: [:], settings: IPhoneAppSettings(), service: service)
            model.runtimeTools(for: project.id).iPhoneApps[root.resolvingSymlinksInPath().path] = workspace
            model.switchPanel(.iphone)
            await workspace.refresh()
            guard workspace.projects.isEmpty, workspace.error == nil else { throw DriverError("Empty iPhone state failed") }
            return
        }
        let workspace = model.iPhoneApp(for: project)
        if phase == "create" {
            try await workspace.create(name: "Pocket", bundleID: "com.example.Pocket")
            guard workspace.settings.scheme == "Pocket", workspace.settings.projectPath == "Pocket/Pocket.xcodeproj" else { throw DriverError("Native starter creation failed") }
            if let caller = model.selectedSession {
                let denied = await model.performAgentTool(["name": "ios_build", "arguments": ["projectPath": "Pocket/Pocket.xcodeproj", "scheme": "Pocket", "simulatorID": "fixture", "action": "run"]], callerID: caller.id, projectID: project.id)
                guard denied["isError"]?.bool == true else { throw DriverError("Agent ran on an unshared simulator") }
            }
            let isolated = project.editorURL.appendingPathComponent("isolated")
            try FileManager.default.createDirectory(at: isolated, withIntermediateDirectories: false)
            let isolatedService = IPhoneBuildService(root: isolated, environment: [:]) { _, args, _, _ in
                let output = args.contains("-version") ? "Xcode fixture" : (args.contains("devices") ? #"{"devices":{}}"# : #"{"project":{"schemes":["Child"]}}"#)
                return CommandResult(status: 0, stdout: Data(output.utf8), stderr: Data(), timedOut: false)
            }
            model.runtimeTools(for: project.id).iPhoneApps[isolated.resolvingSymlinksInPath().path] = IPhoneAppWorkspace(root: isolated, environment: [:], settings: IPhoneAppSettings(), service: isolatedService)
            var task = AgentTask(prompt: "iPhone fixture")
            task.workspace = AgentWorkspace(rootPath: project.path, workingPath: isolated.path, branch: "fixture", baseCommit: "fixture")
            var child = SessionMeta(projectID: project.id, agent: .codex, mode: .plan, agentTask: task)
            let arguments: JSONValue = ["name": "Child", "bundleID": "com.example.Child"]
            var readOnlyRejected = false
            do { _ = try await model.performIPhoneTool("ios_create_app", args: arguments, caller: child, project: project) }
            catch { readOnlyRejected = true }
            guard readOnlyRejected else { throw DriverError("Read-only session created an app") }
            child.mode = .ask
            let created = try await model.performIPhoneTool("ios_create_app", args: arguments, caller: child, project: project)
            guard created["isError"]?.bool != true, FileManager.default.fileExists(atPath: isolated.appendingPathComponent("Child/Child.xcodeproj").path),
                  !FileManager.default.fileExists(atPath: project.editorURL.appendingPathComponent("Child").path) else { throw DriverError("Agent starter escaped its workspace") }
            let result = try await workspace.perform(.build)
            guard result.succeeded, result.appPath?.hasSuffix("Pocket.app") == true else { throw DriverError("Build fixture failed") }
            model.updateProject(project.id) { $0.iPhoneApp = workspace.settings }
            log("iPhone starter creation, build result, read-only/unshared-device rejection and isolated-workspace routing passed")
        } else if phase == "error" {
            workspace.result = IPhoneBuildResult(succeeded: false, output: project.path + "/Pocket/Pocket/ContentView.swift:21:7: error: Cannot find 'missingTitle' in scope\n** BUILD FAILED **")
        } else if phase == "restore" {
            guard project.iPhoneApp?.projectPath == "Pocket/Pocket.xcodeproj", project.iPhoneApp?.scheme == "Pocket" else { throw DriverError("iPhone settings were not restored") }
            log("iPhone project and scheme persistence passed")
        }
    }
}
#endif
