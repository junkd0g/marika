#if DEBUG
import AppKit
import MarikaCore

extension DebugDriver {
    static func checkWorkspaceWindows(_ primary: AppModel, directory: String?) async throws {
        guard let first = primary.selectedProject,
              let second = primary.workspace.projects.first(where: { $0.id != first.id }),
              let firstSession = primary.selectedSessionID,
              let main = primary.windows.window(for: primary.windowID),
              let secondSpace = second.spaceID else { throw DriverError("Missing window fixtures") }
        let firstSpace = primary.selectedSpace.id
        let firstLayout = primary.layout(for: first.id)

        main.makeKeyAndOrderFront(nil)
        try await pause(0.25)
        let newWindow = try workspaceMenuItem("New Window", in: "File")
        guard newWindow.keyEquivalent == "n", newWindow.keyEquivalentModifierMask == .command else {
            throw DriverError("New Window must use Command-N")
        }
        try performWorkspaceMenuItem(newWindow)
        for _ in 0..<60 where primary.windows.models.count < 2 { try await pause(0.05) }

        guard let secondary = primary.windows.models.first(where: { $0 !== primary }),
              let side = primary.windows.window(for: secondary.windowID),
              side !== main, main.isVisible, side.isVisible, side.tabbingMode == .disallowed,
              secondary.selectedSpace.id == firstSpace, secondary.selectedSessionID == firstSession else {
            throw DriverError("File > New Window didn't open a separate workspace at the current location")
        }

        if let display = NSScreen.screens.first(where: { $0.frame != main.screen?.frame }) {
            side.setFrameOrigin(NSPoint(x: display.visibleFrame.minX + 25, y: display.visibleFrame.minY + 25))
            try await pause(0.2)
            guard side.screen?.frame == display.frame, main.screen?.frame != display.frame else {
                throw DriverError("The two workspace windows could not be placed on different displays")
            }
            log("Workspace windows are visible on separate displays")
        }
        side.makeKeyAndOrderFront(nil)
        try await pause(0.25)
        try performWorkspaceMenuItem(workspaceMenuItem("Needs Attention", in: "Navigate"))
        try await pause(0.2)
        guard secondary.selectedSpace.section == .attention, primary.selectedSpace.section == .projects else {
            throw DriverError("Wrong window menu target. First: \(primary.selectedSpace.section.rawValue). Second: \(secondary.selectedSpace.section.rawValue). Key: \(NSApp.keyWindow?.title ?? "none").")
        }

        secondary.switchPanel(.changes)
        guard secondary.layout(for: first.id).panel == .changes, primary.layout(for: first.id) == firstLayout else {
            throw DriverError("A project tab or layout was mirrored")
        }
        secondary.selectSpace(secondSpace)
        guard secondary.selectedProject?.id == second.id, primary.selectedProject?.id == first.id else {
            throw DriverError("Switching Spaces moved both windows")
        }

        let secondSession = try await current(secondary)
        secondSession.draft = "Shared draft from the second window"
        guard primary.controllers[secondSession.id] === secondSession else { throw DriverError("A second agent controller was created") }

        if let directory {
            main.setContentSize(NSSize(width: 920, height: 610))
            side.setContentSize(NSSize(width: 1150, height: 780))
            NSApp.appearance = NSAppearance(named: .aqua)
            try await pause(0.3)
            try snapshot(to: directory + "/workspace-light.png", title: nil, windowOverride: side)
            try snapshot(to: directory + "/workspace-light-compact.png", title: "Marika", windowOverride: main)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            try await pause(0.3)
            try snapshot(to: directory + "/workspace-dark.png", title: nil, windowOverride: side)
        }

        secondary.selectSpace(firstSpace)
        guard secondary.layout(for: first.id).panel == .changes else { throw DriverError("The second window forgot its project tab") }
        primary.switchPanel(.browser)
        try await pause(0.2)
        secondary.switchPanel(.browser)
        try await pause(0.2)
        guard primary.windows.owner(of: .browser, in: first.id) == primary.windowID else {
            throw DriverError("The browser lost its native view to the other window")
        }
        primary.switchPanel(.conversation)
        try await pause(0.3)
        guard primary.windows.owner(of: .browser, in: first.id) == secondary.windowID else {
            throw DriverError("The second window could not take over the available browser")
        }
        if let screen = side.screen {
            side.setFrame(NSRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40,
                                 width: 1010, height: 670), display: true)
        }
        try await pause(0.2)
        let savedFrame = side.frame
        let savedDisplay = side.screen?.frame
        side.performClose(nil)
        try await pause(0.3)
        guard main.isVisible, primary.windows.models.count == 1, primary.selectedSessionID == firstSession,
              primary.windows.owner(of: .browser, in: first.id) == nil else {
            throw DriverError("Unexpected close state. Windows: \(primary.windows.models.count). Main visible: \(main.isVisible). Second visible: \(side.isVisible). Session unchanged: \(primary.selectedSessionID == firstSession). Browser claimed: \(primary.windows.owner(of: .browser, in: first.id) != nil).")
        }
        main.makeKeyAndOrderFront(nil)
        try await pause(0.2)
        try performWorkspaceMenuItem(workspaceMenuItem("New Window", in: "File"))
        for _ in 0..<60 where primary.windows.models.count < 2 { try await pause(0.05) }
        try await pause(0.3)
        guard let reopened = primary.windows.models.first(where: { $0 !== primary }),
              let reopenedWindow = primary.windows.window(for: reopened.windowID),
              reopened.commandPanel == .browser,
              reopenedWindow.screen?.frame == savedDisplay,
              abs(reopenedWindow.frame.minX - savedFrame.minX) < 3, abs(reopenedWindow.frame.minY - savedFrame.minY) < 3,
              abs(reopenedWindow.frame.width - savedFrame.width) < 3, abs(reopenedWindow.frame.height - savedFrame.height) < 3 else {
            throw DriverError("The reopened window did not restore its display, frame and selected tool")
        }
        reopenedWindow.performClose(nil)
        guard await primary.save(), try await primary.store.loadTranscript(secondSession.id).isEmpty,
              (try await primary.store.loadWorkspace()).sessions.first(where: { $0.id == secondSession.id })?.draft?.text == secondSession.draft else {
            throw DriverError("Data edited in the second window did not save")
        }
        log("Workspace windows passed: separate Space and menu focus, shared chat data, browser handoff, and restored display, frame and tool")
    }

    static func setFullScreen(in window: NSWindow, enabled: Bool) async throws {
        if window.styleMask.contains(.fullScreen) != enabled {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try await pause(0.2)
        }
        if window.styleMask.contains(.fullScreen) != enabled {
            let transition = WindowTransition()
            let event = enabled ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
            let observer = NotificationCenter.default.addObserver(forName: event, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { transition.finished = true }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            window.toggleFullScreen(nil)
            for _ in 0..<140 where !transition.finished { try await pause(0.05) }
            guard transition.finished else {
                throw DriverError("Window \(window.windowNumber) did not \(enabled ? "enter" : "exit") full screen")
            }
        }
        guard window.styleMask.contains(.fullScreen) == enabled else { throw DriverError("Full-screen transition failed") }
        try await pause(0.2)
    }

    static func checkWorkspaceFullScreen(_ primary: AppModel) async throws {
        guard let main = primary.windows.window(for: primary.windowID) else { throw DriverError("Missing primary window") }
        try await setFullScreen(in: main, enabled: true)
        guard primary.fullScreenTopInset > 0, let root = main.contentView else {
            throw DriverError("The full-screen workspace did not reserve room for the system menu bar")
        }
        for name in ["space-create", "space-options"] {
            guard let control = marker(in: root, named: name),
                  control.convert(control.bounds, to: root).maxY <= root.bounds.maxY - primary.fullScreenTopInset else {
                throw DriverError("The system menu-bar area overlaps " + name)
            }
        }

        try await editSpaceUI(name: "Full Screen Test", color: "teal", keyboard: true, model: primary)
        guard primary.selectedSpace.name == "Full Screen Test", main.styleMask.contains(.fullScreen) else {
            throw DriverError("New Space didn't activate while full screen")
        }
        try performWorkspaceMenuItem(workspaceMenuItem("New Window", in: "File"))
        for _ in 0..<60 where primary.windows.models.count < 2 { try await pause(0.05) }
        guard let secondary = primary.windows.models.first(where: { $0 !== primary }),
              let side = primary.windows.window(for: secondary.windowID),
              secondary.selectedSpace.id == primary.selectedSpace.id else {
            throw DriverError("New Window from full screen did not open the current Space independently")
        }
        // Opening and resizing a window can leave a Space transition in progress.
        try await pause(0.65)
        log("Entering full screen in the new workspace window")
        try await setFullScreen(in: side, enabled: true)
        let exit = try workspaceMenuItem("Exit Full Screen", in: "Window")
        guard exit.keyEquivalent == "f", exit.keyEquivalentModifierMask == [.control, .command] else {
            throw DriverError("Exit Full Screen must use Control-Command-F")
        }
        try performWorkspaceMenuItem(exit)
        for _ in 0..<140 where side.styleMask.contains(.fullScreen) || secondary.fullScreenTopInset > 0 {
            try await pause(0.05)
        }
        guard !side.styleMask.contains(.fullScreen), secondary.fullScreenTopInset == 0,
              side.styleMask.contains(.resizable), side.standardWindowButton(.closeButton)?.isEnabled == true else {
            throw DriverError("The secondary window did not regain its native resizable frame and close button")
        }
        let originalWidth = side.frame.width
        side.setContentSize(NSSize(width: originalWidth > 1030 ? 980 : 1080, height: 650))
        guard abs(side.frame.width - originalWidth) > 10 else { throw DriverError("The secondary window would not resize") }

        try await pause(0.65)
        log("Re-entering full screen after restoring and resizing the window")
        try await setFullScreen(in: side, enabled: true)
        let close = try workspaceMenuItem("Close Window", in: "File")
        guard close.keyEquivalent == "w", close.keyEquivalentModifierMask == .command else {
            throw DriverError("Close Window must use Command-W")
        }
        try performWorkspaceMenuItem(close)
        for _ in 0..<140 where side.isVisible { try await pause(0.05) }
        guard !side.isVisible, primary.windows.models.count == 1, main.styleMask.contains(.fullScreen) else {
            throw DriverError("Closing the full-screen secondary window did not preserve the original window")
        }
        try await setFullScreen(in: main, enabled: false)
        log("Full-screen Space creation, secondary window exit, resize and close passed")
    }

    private static func workspaceMenuItem(_ title: String, in name: String) throws -> NSMenuItem {
        guard let root = NSApp.mainMenu else { throw DriverError("No application menu") }
        root.update()
        guard let menu = root.item(withTitle: name)?.submenu else { throw DriverError("Missing " + name + " menu") }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        guard let item = menu.item(withTitle: title), item.isEnabled else { throw DriverError("Missing or disabled menu item " + title) }
        return item
    }

    private static func performWorkspaceMenuItem(_ item: NSMenuItem) throws {
        guard let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            throw DriverError("Couldn't invoke " + item.title)
        }
    }
}
#endif
