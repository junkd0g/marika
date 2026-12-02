import CryptoKit
import Foundation

public actor IPhoneBuildService {
    public typealias Runner = @Sendable (String, [String], URL, Double) async throws -> CommandResult
    public let root: URL
    public let developerDirectory: String?
    private let cache: URL
    private let runCommand: Runner
    private var busy = false

    public init(root: URL, environment: [String: String], cache: URL? = nil, runner: Runner? = nil) {
        self.root = root.resolvingSymlinksInPath()
        let environment = AppleToolchain.environment(environment)
        developerDirectory = environment["DEVELOPER_DIR"]
        let key = SHA256.hash(data: Data(self.root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        self.cache = (cache ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Marika/iPhoneBuilds"))
            .appendingPathComponent(key)
        runCommand = runner ?? { tool, arguments, directory, timeout in
            try await Command.run(URL(fileURLWithPath: "/usr/bin/" + tool), arguments, workingDirectory: directory,
                                  environment: environment, timeout: timeout, outputLimit: 2_000_000)
        }
    }

    public func checkToolchain() async throws -> String {
        let result = try await checked("xcodebuild", ["-version"], timeout: 20)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func simulators() async throws -> [DeviceTarget] {
        try DeviceCommands.simulators(try await checked("xcrun", ["simctl", "list", "devices", "available", "--json"]).stdout)
            .filter { ($0.deviceTypeIdentifier ?? $0.name).localizedCaseInsensitiveContains("iPhone") }
    }

    public func projects() throws -> [XcodeProject] {
        let ignored: Set<String> = [".git", ".build", "build", "DerivedData", "node_modules", "Pods", "Carthage"]
        guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return [] }
        var projects: [XcodeProject] = []
        var count = 0
        for case let url as URL in iterator {
            count += 1
            if count > 20_000 { break }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true || ignored.contains(url.lastPathComponent) || iterator.level > 5 { iterator.skipDescendants(); continue }
            if values.isDirectory == true, ["xcodeproj", "xcworkspace"].contains(url.pathExtension) {
                let path = url.resolvingSymlinksInPath().path
                guard path.hasPrefix(root.path + "/") else { iterator.skipDescendants(); continue }
                projects.append(XcodeProject(path: String(path.dropFirst(root.path.count + 1))))
                iterator.skipDescendants()
            }
        }
        return projects.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func schemes(project: XcodeProject) async throws -> [String] {
        _ = try validate(project)
        let result = try await checked("xcodebuild", project.arguments + ["-list", "-json"], timeout: 90)
        let json = try JSONValue(parsing: result.stdout)
        return (json["project"]?["schemes"]?.array ?? json["workspace"]?["schemes"]?.array ?? []).compactMap(\.string).sorted()
    }

    public func create(name: String, bundleID: String) throws -> XcodeProject {
        guard !busy else { throw AgentError.launchFailed("Wait for the current iPhone build to finish.") }
        return try IPhoneProjectTemplate.create(name: name, bundleID: bundleID, at: root)
    }

    public func execute(project: XcodeProject, scheme: String, simulatorID: String, action: IPhoneBuildAction,
                        authorizeDevice: @escaping @Sendable () async throws -> Void = {},
                        progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> IPhoneBuildResult {
        guard !busy else { throw AgentError.launchFailed("An iPhone build is already running in this workspace.") }
        busy = true
        defer { busy = false }
        _ = try validate(project)
        guard !scheme.isEmpty, scheme.count <= 200, !scheme.contains("\n"), !scheme.contains("\0") else { throw AgentError.launchFailed("Choose an Xcode scheme.") }
        let devices = try await simulators()
        guard let simulator = devices.first(where: { $0.identifier == simulatorID }) else { throw AgentError.launchFailed("Choose an available iPhone simulator.") }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let derived = cache.appendingPathComponent("DerivedData")
        let common = project.arguments + ["-scheme", scheme, "-configuration", "Debug", "-sdk", "iphonesimulator",
                                          "-destination", "platform=iOS Simulator,id=" + simulatorID,
                                          "-derivedDataPath", derived.path, "CODE_SIGNING_ALLOWED=NO"]
        let resultURL = action == .test ? cache.appendingPathComponent("Test-\(UUID()).xcresult") : nil
        var arguments = common
        if let resultURL { arguments += ["-resultBundlePath", resultURL.path, "-parallel-testing-enabled", "NO"] }
        arguments.append(action == .test ? "test" : "build")
        if action == .test { try await authorizeDevice() }
        progress(action == .test ? "Running tests on \(simulator.name)…" : "Building \(scheme)…")
        let result = try await runCommand("xcodebuild", arguments, root, 900)
        var output = result.output + result.errorOutput
        if result.timedOut { output += "\nXcode operation timed out after 15 minutes." }
        guard result.succeeded else { return IPhoneBuildResult(succeeded: false, output: output, resultPath: resultURL?.path) }
        if action == .test { return IPhoneBuildResult(succeeded: true, output: output, resultPath: resultURL?.path) }
        let settings = try await checked("xcodebuild", common + ["-showBuildSettings", "-json"], timeout: 90)
        let product = try Self.appProduct(settings.stdout)
        guard FileManager.default.fileExists(atPath: product.path) else { throw AgentError.launchFailed("Xcode succeeded but the app product is missing: " + product.path) }
        if action == .run {
            try await authorizeDevice()
            progress("Starting \(simulator.name)…")
            if !simulator.isReady { _ = try await checked("xcrun", ["simctl", "boot", simulatorID]) }
            _ = try await checked("xcrun", ["simctl", "bootstatus", simulatorID, "-b"], timeout: 180)
            try await authorizeDevice()
            progress("Installing and launching \(scheme)…")
            _ = try await checked("xcrun", ["simctl", "install", simulatorID, product.path], timeout: 90)
            try await authorizeDevice()
            let launched = try await checked("xcrun", ["simctl", "launch", "--terminate-running-process", simulatorID, product.bundleID])
            output += "\n" + launched.output
        }
        return IPhoneBuildResult(succeeded: true, output: output, appPath: product.path, bundleID: product.bundleID)
    }

    public static func appProduct(_ data: Data) throws -> (path: String, bundleID: String) {
        let entries = try JSONValue(parsing: data).array ?? []
        let apps = entries.compactMap { $0["buildSettings"] }.filter {
            $0["WRAPPER_EXTENSION"]?.string == "app" && $0["PLATFORM_NAME"]?.string == "iphonesimulator"
        }
        guard apps.count == 1, let app = apps.first, let folder = app["TARGET_BUILD_DIR"]?.string,
              let product = app["FULL_PRODUCT_NAME"]?.string, let bundle = app["PRODUCT_BUNDLE_IDENTIFIER"]?.string,
              folder.hasPrefix("/"), !product.contains("/"), product.hasSuffix(".app"), !bundle.isEmpty else {
            throw AgentError.launchFailed("Choose a scheme with one iOS application target.")
        }
        return (URL(fileURLWithPath: folder).appendingPathComponent(product).path, bundle)
    }

    private func validate(_ project: XcodeProject) throws -> URL {
        guard !project.path.hasPrefix("/"), !project.path.contains("\0"), !project.path.split(separator: "/").contains("..") else {
            throw AgentError.launchFailed("Choose an Xcode project inside this workspace.")
        }
        let url = root.appendingPathComponent(project.path).resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/"), ["xcodeproj", "xcworkspace"].contains(url.pathExtension),
              FileManager.default.fileExists(atPath: url.path) else { throw AgentError.launchFailed("The Xcode project is missing or outside this workspace.") }
        return url
    }

    private func checked(_ tool: String, _ arguments: [String], timeout: Double = 45) async throws -> CommandResult {
        let result = try await runCommand(tool, arguments, root, timeout)
        guard result.succeeded else {
            let detail = (result.errorOutput + result.output).suffix(6000)
            throw AgentError.launchFailed(result.timedOut ? "Xcode tool timed out." : "\(tool) failed. Install full Xcode and an iOS simulator runtime.\n\(detail)")
        }
        return result
    }
}
