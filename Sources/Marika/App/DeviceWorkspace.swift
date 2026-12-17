import AppKit
import MarikaCore
import Observation

@MainActor @Observable final class DeviceWorkspace {
    let service: DeviceService
    var inventory = DeviceInventory()
    var selectedID: String?
    var frame: DeviceFrame?
    var hierarchy = ""
    var error: String?
    var busy = false
    var refreshing = false
    var selected: DeviceTarget? { inventory.devices.first { $0.id == selectedID } }
    init(environment: [String: String], service: DeviceService? = nil) { self.service = service ?? DeviceService(environment: environment) }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        inventory = await service.inventory()
    }
    func capture() async {
        guard let target = selected, target.isReady, !busy else { return }
        do {
            let captured = try await service.screenshot(target)
            if selectedID == target.id { frame = captured; error = nil }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
    func perform(_ action: DeviceAction) async {
        guard let target = selected, !busy else { return }
        busy = true; error = nil
        do { _ = try await service.perform(action, on: target) }
        catch { self.error = error.localizedDescription }
        busy = false
        await refresh()
        await capture()
    }
}

extension AppModel {
    func devices(for project: Project) -> DeviceWorkspace {
        if let value = projectRuntimeTools[project.id]?.devices { return value }
        let value = DeviceWorkspace(environment: toolEnvironment)
        value.selectedID = self.project(id: project.id)?.deviceSettings?.selectedID
        runtimeTools(for: project.id).devices = value
        return value
    }
    func selectDevice(_ id: String?, project: Project) {
        let workspace = devices(for: project)
        workspace.selectedID = id; workspace.frame = nil; workspace.hierarchy = ""
        updateProject(project.id) {
            var settings = $0.deviceSettings ?? DeviceSettings()
            if settings.selectedID != id { settings.agentAccess = false }
            settings.selectedID = id; $0.deviceSettings = settings
        }
    }
    func performDeviceTool(_ name: String, args: JSONValue, caller: SessionMeta, project: Project) async throws -> JSONValue {
        guard let settings = self.project(id: project.id)?.deviceSettings, settings.agentAccess,
              let permitted = settings.selectedID else { throw AgentError.launchFailed("Choose a device and enable Agent access in Devices first.") }
        let workspace = devices(for: project)
        await workspace.refresh()
        guard self.project(id: project.id)?.deviceSettings == settings else { throw CancellationError() }
        guard let device = workspace.inventory.devices.first(where: { $0.id == permitted }) else { throw AgentError.launchFailed("The shared device is unavailable. Refresh Devices.") }
        if name == "device_list" {
            return BrowserTools.text(String(decoding: try JSONEncoder().encode([device]), as: UTF8.self))
        }
        guard args["id"]?.string == permitted else { throw AgentError.launchFailed("This project only grants access to its selected device.") }
        if name == "device_screenshot" {
            let frame = try await workspace.service.screenshot(device)
            guard self.project(id: project.id)?.deviceSettings == settings else { throw CancellationError() }
            return ["content": [["type": "text", "text": .string("Coordinates: \(Int(frame.width)) × \(Int(frame.height)).")],
                                 ["type": "image", "mimeType": "image/png", "data": .string(frame.png.base64EncodedString())]]]
        }
        if name == "device_inspect" {
            let hierarchy = try await workspace.service.inspect(device)
            guard self.project(id: project.id)?.deviceSettings == settings else { throw CancellationError() }
            return BrowserTools.text(hierarchy)
        }
        guard caller.mode != .plan else { throw AgentError.launchFailed("Device input is unavailable in read-only mode.") }
        let action: DeviceAction
        switch args["action"]?.string {
        case "tap":
            guard let x = args["x"]?.int, let y = args["y"]?.int else { throw AgentError.launchFailed("Provide x and y coordinates.") }
            action = .tap(x, y)
        case "swipe":
            guard let x = args["x"]?.int, let y = args["y"]?.int, let endX = args["endX"]?.int, let endY = args["endY"]?.int else { throw AgentError.launchFailed("Provide start and end coordinates.") }
            action = .swipe(x, y, endX, endY)
        case "text": action = .text(args["value"]?.string ?? "")
        case "launch": action = .launch(args["value"]?.string ?? "")
        case "openURL": action = .openURL(args["value"]?.string ?? "")
        case "home": action = .home
        default: throw AgentError.launchFailed("Choose tap, swipe, text, launch, openURL or home.")
        }
        guard self.project(id: project.id)?.deviceSettings == settings else { throw CancellationError() }
        return BrowserTools.text(try await workspace.service.perform(action, on: device))
    }
}
