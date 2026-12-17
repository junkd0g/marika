import Foundation
import Testing
@testable import MarikaCore

struct IPhoneDevelopmentTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("marika-iphone-tests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func templateIsNativeAndCannotOverwriteOrEscape() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try IPhoneProjectTemplate.create(name: "Pocket", bundleID: "com.example.Pocket", at: root)
        #expect(project.path == "Pocket/Pocket.xcodeproj")
        let files = try IPhoneProjectTemplate.files(name: "Pocket", bundleID: "com.example.Pocket")
        #expect(files["Pocket/AppState.swift"]?.contains("@Observable") == true)
        #expect(files["Pocket/ContentView.swift"]?.contains("@AppStorage") == true)
        #expect(files["Pocket.xcodeproj/project.pbxproj"]?.contains("PBXFileSystemSynchronizedRootGroup") == true)
        #expect(files["PocketUITests/AppUITests.swift"]?.contains("testAddsTask") == true)
        #expect(throws: AgentError.self) { try IPhoneProjectTemplate.create(name: "Pocket", bundleID: "com.other.Pocket", at: root) }
        #expect(throws: AgentError.self) { try IPhoneProjectTemplate.create(name: "../Oops", bundleID: "com.example.Oops", at: root) }
        #expect(throws: AgentError.self) { try IPhoneProjectTemplate.files(name: "App", bundleID: "com.bad;INJECTION=YES") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Pocket"])
    }

    @Test func toolchainRespectsExplicitChoiceAndFindsFullXcode() {
        let base = ["PATH": "/usr/bin"]
        let env = AppleToolchain.environment(base, selected: "/Library/Developer/CommandLineTools") { $0 == "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild" }
        #expect(env["DEVELOPER_DIR"] == "/Applications/Xcode.app/Contents/Developer")
        #expect(AppleToolchain.environment(["DEVELOPER_DIR": "/custom"], selected: nil, exists: { _ in true })["DEVELOPER_DIR"] == "/custom")
        #expect(AppleToolchain.environment(base, selected: "/selected/Xcode/Contents/Developer", exists: { _ in true })["DEVELOPER_DIR"] == "/selected/Xcode/Contents/Developer")
    }

    @Test func discoversProjectsWithoutEnteringDependenciesOrSymlinks() async throws {
        let root = try directory(), outside = try directory()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        _ = try IPhoneProjectTemplate.create(name: "Pocket", bundleID: "com.example.Pocket", at: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Pods/Ignore.xcodeproj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("Outside.xcodeproj"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: outside)
        let service = IPhoneBuildService(root: root, environment: [:])
        let discovered = try await service.projects().map(\.path)
        #expect(discovered == ["Pocket/Pocket.xcodeproj"])
        await #expect(throws: AgentError.self) { try await service.schemes(project: XcodeProject(path: "linked/Outside.xcodeproj")) }
    }

    @Test func parsesProductAndDiagnosticsWithoutChoosingTestRunner() throws {
        let product = try IPhoneBuildService.appProduct(Data(#"[{"buildSettings":{"WRAPPER_EXTENSION":"xctest"}},{"buildSettings":{"WRAPPER_EXTENSION":"app","PLATFORM_NAME":"iphonesimulator","TARGET_BUILD_DIR":"/tmp/build folder","FULL_PRODUCT_NAME":"Pocket.app","PRODUCT_BUNDLE_IDENTIFIER":"com.example.Pocket"}}]"#.utf8))
        #expect(product.path == "/tmp/build folder/Pocket.app" && product.bundleID == "com.example.Pocket")
        #expect(throws: AgentError.self) { try IPhoneBuildService.appProduct(Data("[]".utf8)) }
        let messages = XcodeDiagnostic.parse("/tmp/a b.swift:10:4: error: Missing value\n/tmp/a b.swift:10:4: error: Missing value\n/tmp/c.swift:2: warning: Unused value")
        #expect(messages.count == 2 && messages[0].line == 10 && messages[1].severity == "warning")
    }

    private actor Calls {
        var values: [[String]] = []
        func add(_ values: [String]) { self.values.append(values) }
    }

    @Test func buildFailureAndRevokedAccessNeverInstallApp() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try IPhoneProjectTemplate.create(name: "Pocket", bundleID: "com.example.Pocket", at: root)
        let calls = Calls()
        let app = root.appendingPathComponent("Pocket.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        let simulator = #"{"devices":{"iOS-18":[{"udid":"fixture","name":"iPhone","state":"Shutdown","isAvailable":true}]}}"#
        let service = IPhoneBuildService(root: root, environment: [:], cache: root.appendingPathComponent("cache")) { tool, args, directory, _ in
            #expect(directory == root.resolvingSymlinksInPath())
            await calls.add([tool] + args)
            let output: String
            if args.contains("devices") { output = simulator }
            else if args.contains("-showBuildSettings") {
                let value: JSONValue = [["buildSettings": ["WRAPPER_EXTENSION": "app", "PLATFORM_NAME": "iphonesimulator", "TARGET_BUILD_DIR": .string(root.path), "FULL_PRODUCT_NAME": "Pocket.app", "PRODUCT_BUNDLE_IDENTIFIER": "com.example.Pocket"]]]
                output = String(decoding: try value.serialized(), as: UTF8.self)
            } else { output = "build passed" }
            return CommandResult(status: 0, stdout: Data(output.utf8), stderr: Data(), timedOut: false)
        }
        await #expect(throws: AgentError.self) {
            try await service.execute(project: project, scheme: "Pocket", simulatorID: "fixture", action: .run,
                                      authorizeDevice: { throw AgentError.launchFailed("Revoked") })
        }
        let recorded = await calls.values
        #expect(recorded.contains { $0.contains("CODE_SIGNING_ALLOWED=NO") && $0.last == "build" })
        #expect(!recorded.contains { $0.contains("install") || $0.contains("boot") || $0.contains("launch") })
        let failing = IPhoneBuildService(root: root, environment: [:], cache: root.appendingPathComponent("cache")) { _, args, _, _ in
            CommandResult(status: args.contains("devices") ? 0 : 65, stdout: Data((args.contains("devices") ? simulator : "/tmp/a.swift:1:2: error: Bad syntax").utf8), stderr: Data(), timedOut: false)
        }
        let failure = try await failing.execute(project: project, scheme: "Pocket", simulatorID: "fixture", action: .run)
        #expect(!failure.succeeded && failure.diagnostics.count == 1)
    }

    @Test func settingsRoundTripInWorkspace() throws {
        var project = Project(path: "/tmp/app")
        var settings = IPhoneAppSettings(); settings.projectPath = "Pocket/Pocket.xcodeproj"; settings.scheme = "Pocket"; settings.simulatorID = "fixture"
        project.iPhoneApp = settings
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project)).iPhoneApp == settings)
        #expect(try JSONDecoder().decode(Project.self, from: Data(#"{"id":"00000000-0000-0000-0000-000000000001","path":"/tmp","name":"old"}"#.utf8)).iPhoneApp == nil)
        #expect(!ProjectPanel.iphone.hasShortcut)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARIKA_IPHONE_SMOKE_ROOT"] != nil))
    func liveXcodeStarter() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: environment["MARIKA_IPHONE_SMOKE_ROOT"]!)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let service = IPhoneBuildService(root: root, environment: environment)
        let project = try await service.create(name: "FirstIPhoneApp", bundleID: "com.marika.fixture.FirstIPhoneApp")
        #expect(try await service.schemes(project: project).contains("FirstIPhoneApp"))
        let devices = try await service.simulators()
        let simulatorID = environment["MARIKA_IPHONE_SMOKE_SIMULATOR"] ?? devices.first!.identifier
        let built = try await service.execute(project: project, scheme: "FirstIPhoneApp", simulatorID: simulatorID, action: .run)
        try built.output.write(to: root.appendingPathComponent("build.log"), atomically: true, encoding: .utf8)
        try #require(built.succeeded, "See build.log")
        try await Task.sleep(for: .seconds(1))
        let target = try #require(devices.first { $0.identifier == simulatorID })
        let frame = try await DeviceService(environment: environment).screenshot(target)
        try frame.png.write(to: root.appendingPathComponent("simulator.png"))
        let tested = try await service.execute(project: project, scheme: "FirstIPhoneApp", simulatorID: simulatorID, action: .test)
        try tested.output.write(to: root.appendingPathComponent("test.log"), atomically: true, encoding: .utf8)
        try #require(tested.succeeded, "See test.log")
        print("Native iPhone starter built, installed, launched and tested. Evidence: \(root.path)")
    }
}
