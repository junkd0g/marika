import AppKit
import CoreGraphics
import MarikaCore
import Observation
import SwiftUI

struct WorkspaceWindowRequest: Codable, Hashable {
    var id = UUID()
    var sourceID: UUID
    var spaceID: UUID? = nil

}

extension FocusedValues {
    @Entry var workspaceModel: AppModel?
}

@MainActor
@Observable
final class WorkspaceWindows {
    @ObservationIgnored private let windows = NSMapTable<NSWindow, AppModel>.weakToWeakObjects()
    private var lastFocusedID: UUID?
    private var attachedModelIDs = Set<UUID>()
    private var placementKeys: [UUID: String] = [:]
    private var savedPlacements: [String: Placement]?
    @ObservationIgnored private var fullScreenCloseRequests: [Int: ContinuousClock.Instant] = [:]

    private struct Placement: Codable, Equatable {
        var displayID: String
        var frame: CGRect
        var spaceID: UUID
        var sessionID: UUID?
        var panel: ProjectPanel?
    }

    private struct NativePane: Hashable {
        let panel: ProjectPanel
        let projectID: UUID
    }

    private var nativePaneOwners: [NativePane: UUID] = [:]

    var models: [AppModel] {
        windows.objectEnumerator()?.allObjects.compactMap { $0 as? AppModel } ?? []
    }

    var focused: AppModel? {
        let lastFocusedID = lastFocusedID
        if let key = NSApp?.keyWindow, let model = windows.object(forKey: key.sheetParent ?? key) { return model }
        let available = models
        return available.first { $0.windowID == lastFocusedID } ?? available.first
    }

    func attach(_ window: NSWindow, to model: AppModel) {
        let isNew = !attachedModelIDs.contains(model.windowID)
        windows.setObject(model, forKey: window)
        attachedModelIDs.insert(model.windowID)
        if isNew, let key = placementKeys[model.windowID], let placement = savedPlacements?[key] {
            restoreFrame(placement, in: window)
        }
        if window.isKeyWindow { lastFocusedID = model.windowID }
    }

    func didFocus(_ window: NSWindow) {
        lastFocusedID = windows.object(forKey: window)?.windowID
    }

    func detach(_ window: NSWindow) {
        fullScreenCloseRequests[window.windowNumber] = nil
        if let model = windows.object(forKey: window) {
            savePlacement(of: model, in: window)
            placementKeys[model.windowID] = nil
            attachedModelIDs.remove(model.windowID)
            nativePaneOwners = nativePaneOwners.filter { $0.value != model.windowID }
            model.visibleChatSessionIDs.removeAll()
        }
        windows.removeObject(forKey: window)
    }

    func prepare(_ model: AppModel) {
        guard let spaceID = model.windowOriginSpaceID else { return }
        if savedPlacements == nil {
            let data = try? Data(contentsOf: placementFile(for: model))
            savedPlacements = data.flatMap { try? JSONDecoder().decode([String: Placement].self, from: $0) } ?? [:]
        }
        let occupied = Set(placementKeys.values)
        var slot = 0
        while occupied.contains("\(spaceID.uuidString)/\(slot)") { slot += 1 }
        let key = "\(spaceID.uuidString)/\(slot)"
        placementKeys[model.windowID] = key
        guard let placement = savedPlacements?[key], placement.spaceID == spaceID,
              let sessionID = placement.sessionID,
              let session = model.workspace.sessions.first(where: { $0.id == sessionID }),
              model.project(id: session.projectID)?.spaceID == spaceID else { return }
        model.openAgentChat(sessionID)
        if let panel = placement.panel, panel != .conversation { model.switchPanel(panel) }
    }

    func savePlacement(of model: AppModel, in window: NSWindow) {
        guard let key = placementKeys[model.windowID], !window.styleMask.contains(.fullScreen),
              let screen = window.screen, let id = displayID(for: screen) else { return }
        let visible = screen.visibleFrame
        let frame = window.frame.offsetBy(dx: -visible.minX, dy: -visible.minY)
        let placement = Placement(displayID: id, frame: frame, spaceID: model.selectedSpace.id,
                                  sessionID: model.selectedSessionID, panel: model.commandPanel)
        guard savedPlacements?[key] != placement else { return }
        savedPlacements?[key] = placement
        if let data = try? JSONEncoder().encode(savedPlacements ?? [:]) {
            try? data.write(to: placementFile(for: model), options: .atomic)
        }
    }

    private func placementFile(for model: AppModel) -> URL {
        model.store.root.appendingPathComponent("window-placements.json")
    }

    private func restoreFrame(_ placement: Placement, in window: NSWindow) {
        guard let screen = NSScreen.screens.first(where: { displayID(for: $0) == placement.displayID })
                ?? window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = CGSize(width: min(placement.frame.width, visible.width), height: min(placement.frame.height, visible.height))
        let origin = CGPoint(
            x: min(max(visible.minX + placement.frame.minX, visible.minX), visible.maxX - size.width),
            y: min(max(visible.minY + placement.frame.minY, visible.minY), visible.maxY - size.height))
        window.setFrame(CGRect(origin: origin, size: size), display: false)
    }

    private func displayID(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    func show(_ modelID: UUID) {
        window(for: modelID)?.makeKeyAndOrderFront(nil)
    }

    func close(_ window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        if window.styleMask.contains(.fullScreen), windows.object(forKey: window) != nil {
            let now = ContinuousClock.now
            if let requested = fullScreenCloseRequests[window.windowNumber], requested.duration(to: now) < .seconds(2) {
                return
            }
            fullScreenCloseRequests[window.windowNumber] = now
            window.toggleFullScreen(nil)
        } else {
            window.performClose(nil)
        }
    }

    func didExitFullScreen(_ window: NSWindow) {
        guard let request = fullScreenCloseRequests.removeValue(forKey: window.windowNumber),
              request.duration(to: .now) < .seconds(8) else { return }
        // Complete the native close after AppKit has restored its window controls.
        DispatchQueue.main.async { [weak window] in window?.performClose(nil) }
    }

    func window(for modelID: UUID) -> NSWindow? {
        let existing = windows.keyEnumerator().allObjects.compactMap { $0 as? NSWindow }
        return existing.first { windows.object(forKey: $0)?.windowID == modelID }
    }

    func owner(of panel: ProjectPanel, in projectID: UUID) -> UUID? {
        nativePaneOwners[NativePane(panel: panel, projectID: projectID)]
    }

    func canClaim(_ panel: ProjectPanel, in projectID: UUID, for modelID: UUID) -> Bool {
        attachedModelIDs.contains(modelID) && owner(of: panel, in: projectID) == nil
    }

    func claim(_ panel: ProjectPanel, in projectID: UUID, for modelID: UUID) {
        guard canClaim(panel, in: projectID, for: modelID) else { return }
        nativePaneOwners[NativePane(panel: panel, projectID: projectID)] = modelID
    }

    func release(_ panel: ProjectPanel, in projectID: UUID, for modelID: UUID) {
        let pane = NativePane(panel: panel, projectID: projectID)
        if nativePaneOwners[pane] == modelID { nativePaneOwners[pane] = nil }
    }
}

extension AppModel {
    func windowModel(for projectID: UUID) -> AppModel {
        if let focused = windows.focused, focused.selectedProject?.id == projectID { return focused }
        return windows.models.first { $0.selectedProject?.id == projectID } ?? windows.focused ?? sharedModel
    }
}

struct AdditionalWorkspaceWindow: View {
    let source: AppModel
    let spaceID: UUID?
    @State private var model: AppModel?

    var body: some View {
        Group {
            if let model { WorkspaceWindowContent(model: model) }
            else { Color.clear }
        }
        .task {
            if model == nil {
                let windowModel = AppModel(window: source, spaceID: spaceID)
                windowModel.windows.prepare(windowModel)
                model = windowModel
            }
        }
    }
}

struct WorkspaceWindowContent: View {
    let model: AppModel

    private var title: String {
        [model.selectedSpace.name, model.selectedProject?.name, "Marika"].compactMap { $0 }.joined(separator: " — ")
    }

    var body: some View {
        RootView()
            .environment(model)
            .focusedSceneValue(\.workspaceModel, model)
            .frame(minWidth: 900, minHeight: 600)
            .navigationTitle(title)
            .onChange(of: model.selectedSessionID) { savePlacement() }
            .onChange(of: model.commandPanel) { savePlacement() }
    }

    private func savePlacement() {
        if let window = model.windows.window(for: model.windowID) {
            model.windows.savePlacement(of: model, in: window)
        }
    }
}
