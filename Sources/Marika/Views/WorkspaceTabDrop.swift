import AppKit
import MarikaCore
import SwiftUI

/// Track a local tab drag in window coordinates so pane controls can keep their own drop handlers.
@MainActor
@Observable
final class WorkspaceTabDrop {
    @ObservationIgnored weak var area: WorkspaceTabDropArea.AreaView?
    private(set) var edge: ProjectSplitEdge?

    func update(_ point: NSPoint, in window: NSWindow?) {
        let destination = destination(at: point, in: window)
        if edge != destination { edge = destination }
    }

    func finish(_ point: NSPoint, in window: NSWindow?) -> ProjectSplitEdge? {
        cancel()
        return destination(at: point, in: window)
    }

    func cancel() { if edge != nil { edge = nil } }

    private func destination(at point: NSPoint, in window: NSWindow?) -> ProjectSplitEdge? {
        guard let area, let window, area.window === window else { return nil }
        let location = area.convert(point, from: nil)
        let bounds = area.bounds
        guard area.visibleRect.contains(location) else { return nil }
        return ProjectSplitEdge.target(x: location.x - bounds.minX, y: location.y - bounds.minY,
                                       width: bounds.width, height: bounds.height)
    }
}

struct WorkspaceTabDropArea: NSViewRepresentable {
    let drop: WorkspaceTabDrop

    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ view: AreaView, context: Context) { drop.area = view }

    final class AreaView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct WorkspaceTabInteraction: NSViewRepresentable {
    let drop: WorkspaceTabDrop
    let canSplit: Bool
    let select: () -> Void
    let split: (ProjectSplitEdge) -> Void

    func makeNSView(context: Context) -> TabView { TabView() }
    func updateNSView(_ view: TabView, context: Context) { view.interaction = self }

    final class TabView: NSView {
        var interaction: WorkspaceTabInteraction?
        private var start: NSPoint?
        private var isDragging = false
        private var escapeMonitor: Any?

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent, event.type == .rightMouseDown || event.type == .rightMouseUp { return nil }
            return super.hitTest(point)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window !== newWindow { cancel() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func mouseDown(with event: NSEvent) {
            cancel()
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let interaction else { return }
            let point = event.locationInWindow
            if !isDragging {
                guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
                isDragging = true
                escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] key in
                    let handled = MainActor.assumeIsolated {
                        guard let self, key.window === self.window, key.keyCode == 53 else { return false }
                        self.cancel()
                        return true
                    }
                    return handled ? nil : key
                }
            }
            if interaction.canSplit { interaction.drop.update(point, in: window) }
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil, let interaction else { return }
            let dragged = isDragging
            let destination = dragged && interaction.canSplit ? interaction.drop.finish(event.locationInWindow, in: window) : nil
            cancel()
            if let destination { interaction.split(destination) }
            if !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) { interaction.select() }
        }

        private func cancel() {
            if let escapeMonitor {
                NSEvent.removeMonitor(escapeMonitor)
                self.escapeMonitor = nil
            }
            if isDragging { interaction?.drop.cancel() }
            isDragging = false
            start = nil
        }
    }
}

struct WorkspaceSplitPreview: View {
    let edge: ProjectSplitEdge

    var body: some View {
        GeometryReader { geometry in
            let width = edge.stacked ? geometry.size.width : geometry.size.width / 2
            let height = edge.stacked ? geometry.size.height / 2 : geometry.size.height
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.accentColor.opacity(0.16))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2) }
                .overlay {
                    Label("Split \(edge.rawValue)", systemImage: edge.stacked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                        .font(.system(size: 14, weight: .semibold)).padding(12)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(8).frame(width: width, height: height)
                .offset(x: edge == .right ? width : 0, y: edge == .bottom ? height : 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        #if DEBUG
            .background(DebugViewMarker(name: "workspace-split-preview-" + edge.rawValue))
        #endif
    }
}
