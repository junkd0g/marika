import Foundation
import ImageIO

public actor DeviceService {
    public typealias Runner = @Sendable (String, [String]) async throws -> CommandResult
    private let run: Runner

    public init(environment: [String: String], runner: Runner? = nil) {
        let environment = AppleToolchain.environment(environment)
        run = runner ?? { tool, arguments in
            guard let executable = ShellEnvironment.locate(tool, in: environment) else {
                throw AgentError.launchFailed(tool == "idb" ? "Install idb and idb_companion to control iOS simulator input. See fbidb.io." : "Install \(tool == "adb" ? "Android SDK Platform-Tools (adb)" : "Xcode and select its developer directory") to use this device.")
            }
            return try await Command.run(executable, arguments, environment: environment, timeout: 45, outputLimit: 20_000_000)
        }
    }

    private func checked(_ tool: String, _ arguments: [String]) async throws -> CommandResult {
        let result = try await run(tool, arguments)
        guard result.succeeded else { throw AgentError.launchFailed(String((result.errorOutput.isEmpty ? result.output : result.errorOutput).suffix(4000))) }
        return result
    }

    public func inventory() async -> DeviceInventory {
        var result = DeviceInventory()
        do { result.devices += try DeviceCommands.simulators(try await checked("xcrun", ["simctl", "list", "devices", "available", "--json"]).stdout) }
        catch { result.notices.append("iOS: " + error.localizedDescription) }
        do { result.devices += DeviceCommands.android(try await checked("adb", ["devices", "-l"]).output) }
        catch { result.notices.append("Android: " + error.localizedDescription) }
        return result
    }

    public func perform(_ action: DeviceAction, on target: DeviceTarget) async throws -> String {
        let command = try DeviceCommands.arguments(action, target: target)
        return try await checked(command.0, command.1).output
    }

    public func screenshot(_ target: DeviceTarget) async throws -> DeviceFrame {
        _ = try DeviceCommands.arguments(.home, target: target)
        let data: Data
        if target.platform == .ios {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("marika-device-\(UUID()).png")
            defer { try? FileManager.default.removeItem(at: path) }
            _ = try await checked("xcrun", ["simctl", "io", target.identifier, "screenshot", "--type=png", path.path])
            data = try Data(contentsOf: path)
        } else {
            data = try await checked("adb", ["-s", target.identifier, "exec-out", "screencap", "-p"]).stdout
        }
        guard data.count <= 20_000_000, let image = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double else {
            throw AgentError.launchFailed("The device did not return a valid screenshot under 20 MB.")
        }
        var frame = DeviceFrame(png: data, width: width, height: height)
        frame.inputAvailable = target.platform == .android
        if target.platform == .ios,
           let result = try? await checked("idb", ["describe", "--udid", target.identifier, "--json"]),
           let dimensions = try? JSONValue(parsing: result.stdout)["screen_dimensions"],
           let pointsWide = dimensions["width_points"]?.double, let pointsHigh = dimensions["height_points"]?.double,
           pointsWide > 0, pointsHigh > 0 {
            frame.width = pointsWide; frame.height = pointsHigh
            frame.inputAvailable = true
        }
        return frame
    }

    public func inspect(_ target: DeviceTarget) async throws -> String {
        _ = try DeviceCommands.arguments(.home, target: target)
        if target.platform == .ios { return try await checked("idb", ["ui", "describe-all", "--udid", target.identifier, "--json"]).output }
        let path = "/sdcard/marika-ui-\(UUID().uuidString).xml"
        _ = try await checked("adb", ["-s", target.identifier, "shell", "uiautomator", "dump", path])
        let output = try await checked("adb", ["-s", target.identifier, "exec-out", "cat", path]).output
        _ = try? await checked("adb", ["-s", target.identifier, "shell", "rm", path])
        return output
    }
}
