import AppKit
import MarikaCore
import SwiftUI

struct SpaceSidebarShortcuts<Content: View, Projects: View>: View {
    @Environment(AppModel.self) private var model
    let space: ProjectSpace
    var compact = false
    @ViewBuilder let content: (SpaceSidebarShortcut) -> Content
    @ViewBuilder let projects: () -> Projects
    @Namespace private var coordinateSpace
    @State private var frames: [SpaceSidebarShortcut: CGRect] = [:]
    @State private var hovered: SpaceSidebarShortcut?
    @State private var drag: Drag?

    private static var handleWidth: CGFloat { 20 }

    private struct Drag {
        let shortcut: SpaceSidebarShortcut
        let target: SpaceSidebarShortcut?
    }

    private func tool(_ shortcut: SpaceSidebarShortcut) -> WorkspaceTool? {
        switch shortcut {
        case .design: WorkspaceTool.find(ProjectPanel.design.rawValue)
        case .api: WorkspaceTool.find(ProjectPanel.api.rawValue)
        case .containers: WorkspaceTool.find(ProjectPanel.containers.rawValue)
        default: nil
        }
    }

    private var visible: [SpaceSidebarShortcut] {
        space.sidebarShortcuts.filter { shortcut in
            if let item = tool(shortcut) { return space.pinnedTools.contains(item) }
            if shortcut == .notes || shortcut == .tickets {
                return !space.pinnedTools.contains { $0.id.lowercased() == shortcut.rawValue }
            }
            return shortcut != .usage && shortcut != .pinnedContext
        }
    }

    var body: some View {
        let firstPin = visible.first { tool($0) != nil }
        VStack(spacing: 2) {
            ForEach(visible, id: \.self) { shortcut in
                if shortcut == firstPin { projects() }
                row(shortcut)
            }
            if firstPin == nil { projects() }
        }
        .coordinateSpace(name: coordinateSpace)
    }

    private func row(_ shortcut: SpaceSidebarShortcut) -> some View {
        HStack(spacing: 1) {
            content(shortcut)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: Self.handleWidth, height: compact ? 24 : 30)
                .opacity(hovered == shortcut ? 1 : 0)
                .contentShape(Rectangle())
                .overlay {
                    SidebarReorderHandle { offset, finished in
                        reorder(shortcut, offset: offset, finished: finished)
                    }
                }
                .help("Drag to reorder in \(space.name)")
                .accessibilityHidden(true)
                #if DEBUG
                    .background(DebugViewMarker(name: "space-shortcut-" + shortcut.rawValue))
                #endif
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { hovered = shortcut }
            else if hovered == shortcut { hovered = nil }
        }
        .onGeometryChange(for: CGRect.self) { [coordinateSpace] in
            $0.frame(in: .named(coordinateSpace))
        } action: { frames[shortcut] = $0 }
        .opacity(drag?.shortcut == shortcut ? 0.55 : 1)
        .overlay(alignment: dropAlignment(shortcut)) {
            if drag?.target == shortcut {
                Capsule().fill(Theme.action).frame(height: 2).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .contextMenu {
            if let item = tool(shortcut) {
                Button("Unpin " + item.title) { model.changeCurrentSpace { $0.togglePin(item) } }
            }
            Button("Move Up") { moveBy(-1, shortcut) }.disabled(neighbor(-1, shortcut) == nil)
            Button("Move Down") { moveBy(1, shortcut) }.disabled(neighbor(1, shortcut) == nil)
        }
        .accessibilityAction(named: Text("Move Up")) { moveBy(-1, shortcut) }
        .accessibilityAction(named: Text("Move Down")) { moveBy(1, shortcut) }
    }

    private func reorder(_ shortcut: SpaceSidebarShortcut, offset: CGPoint, finished: Bool) {
        guard let frame = frames[shortcut] else { return }
        let point = CGPoint(x: frame.maxX - Self.handleWidth / 2 + offset.x, y: frame.midY + offset.y)
        let target = frames.first { $0.key != shortcut && $0.value.contains(point) }?.key
        if finished {
            drag = nil
            if let target { move(shortcut, to: target) }
        } else {
            drag = Drag(shortcut: shortcut, target: target)
        }
    }

    private func dropAlignment(_ target: SpaceSidebarShortcut) -> Alignment {
        guard let source = drag?.shortcut, let sourceFrame = frames[source], let targetFrame = frames[target] else { return .top }
        return sourceFrame.minY < targetFrame.minY ? .bottom : .top
    }

    private func neighbor(_ offset: Int, _ shortcut: SpaceSidebarShortcut) -> SpaceSidebarShortcut? {
        let items = visible
        guard let index = items.firstIndex(of: shortcut), items.indices.contains(index + offset) else { return nil }
        return items[index + offset]
    }

    private func moveBy(_ offset: Int, _ shortcut: SpaceSidebarShortcut) {
        if let target = neighbor(offset, shortcut) { move(shortcut, to: target) }
    }

    private func move(_ source: SpaceSidebarShortcut, to target: SpaceSidebarShortcut) {
        guard space.id == model.selectedSpace.id else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            model.editSpaceContent { $0.moveSidebarShortcut(source, to: target, in: space.id) }
        }
    }
}

private struct SidebarReorderHandle: NSViewRepresentable {
    var onDrag: (CGPoint, Bool) -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) { view.onDrag = onDrag }

    final class HandleView: NSView {
        var onDrag: ((CGPoint, Bool) -> Void)?
        private var startY: CGFloat?
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            startY = event.locationInWindow.y
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startY, dragging || abs(event.locationInWindow.y - startY) >= 5 else { return }
            dragging = true
            onDrag?(dragOffset(at: event.locationInWindow), false)
        }

        override func mouseUp(with event: NSEvent) {
            if dragging { onDrag?(dragOffset(at: event.locationInWindow), true) }
            startY = nil
            dragging = false
        }

        private func dragOffset(at point: CGPoint) -> CGPoint {
            let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
            return CGPoint(x: point.x - center.x, y: center.y - point.y)
        }
    }
}
