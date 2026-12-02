import AppKit
import MarikaCore

/// Keeps the destination fixed while the native picker is open.
@MainActor final class ProjectFolderPicker: NSObject, NSOpenSavePanelDelegate {
    private let destination: ProjectSpace
    private let folderSpaces: [String: [String]]
    private let hint = NSTextField(wrappingLabelWithString: "")

    init(workspace: Workspace, destination: ProjectSpace) {
        self.destination = destination
        let others = workspace.spaces.filter { $0.id != destination.id }
        var memberships: [String: [String]] = [:]
        for space in others {
            for path in Set(workspace.projects(in: space.id).map { FilePath.resolved($0.path) }) {
                memberships[path, default: []].append(space.name)
            }
        }
        folderSpaces = memberships
    }

    func choose() -> URL? {
        let panel = makePanel()
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func makePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Open in \(destination.name)"
        panel.message = "Choose a project folder for “\(destination.name)”."
        panel.delegate = self
        if !folderSpaces.isEmpty {
            hint.font = .preferredFont(forTextStyle: .subheadline)
            hint.textColor = .secondaryLabelColor
            hint.maximumNumberOfLines = 2
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 430, height: 36))
            hint.frame = container.bounds.insetBy(dx: 10, dy: 2)
            hint.autoresizingMask = [.width, .height]
            container.addSubview(hint)
            panel.accessoryView = container
            panel.isAccessoryViewDisclosed = true
        }
        return panel
    }

    func panelSelectionDidChange(_ sender: Any?) {
        let url = (sender as? NSOpenPanel)?.urls.first
        let text = otherSpaceHint(for: url)
        hint.stringValue = text
        hint.toolTip = text.isEmpty ? nil : text
    }

    func otherSpaceHint(for url: URL?) -> String {
        let spaces = url.flatMap { folderSpaces[FilePath.resolved($0.path)] } ?? []
        return spaces.isEmpty ? "" : "Also open in " + ListFormatter.localizedString(byJoining: spaces)
    }
}
