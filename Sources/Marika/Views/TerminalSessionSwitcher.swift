import AppKit
import SwiftUI

struct TerminalSwitchSelection {
    var highlighted: UUID?
    var opensOnRelease: Bool

    mutating func move(_ offset: Int, through ids: [UUID]) {
        guard !ids.isEmpty else { highlighted = nil; return }
        let index = highlighted.flatMap { ids.firstIndex(of: $0) }
        highlighted = index.map { ids[($0 + offset + ids.count) % ids.count] } ?? ids.first
    }
}

struct TerminalSessionSwitcher: View {
    let terminal: ProjectTerminal
    let selection: TerminalSwitchSelection
    var select: (UUID) -> Void

    var body: some View {
        let shells = terminal.recentShells
        VStack(alignment: .leading, spacing: 7) {
            Text("Switch shell").font(.headline).padding(.horizontal, 5)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(shells) { shell in
                            row(shell).id(shell.id)
                        }
                    }
                }
                .frame(maxHeight: CGFloat(min(shells.count, 5)) * 44)
                .onChange(of: selection.highlighted, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            Text(selection.opensOnRelease ? "Tab to move  ·  Release Control to switch  ·  Esc to cancel"
                 : "↑ ↓ to move  ·  Return to switch  ·  Esc to cancel")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 5)
        }
        .padding(10)
        .frame(maxWidth: 400)
        .floatingPanel(cornerRadius: 12)
        .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Switch shell")
        #if DEBUG
            .background(DebugViewMarker(name: "terminal-session-switcher"))
        #endif
    }

    private func row(_ shell: ProjectTerminal.Shell) -> some View {
        let highlighted = selection.highlighted == shell.id
        let directory = (shell.directory.path as NSString).abbreviatingWithTildeInPath
        return Button { select(shell.id) } label: {
            HStack(spacing: 9) {
                Image(systemName: "terminal").foregroundStyle(highlighted ? Theme.action : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(shell.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(directory).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(terminal.status(for: shell)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            .background(highlighted ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(highlighted ? [.isSelected] : [])
        .help("Starting directory: \(shell.directory.path)")
    }
}

enum TerminalSwitchInput {
    case cycle(Int), move(Int), accept, releaseControl, cancel, otherKey
}

/// Intercept the existing tab shortcut only while the owning Terminal pane has focus.
struct TerminalSwitchKeys: NSViewRepresentable {
    let isActive: () -> Bool
    let handle: (TerminalSwitchInput) -> Bool

    func makeNSView(context: Context) -> KeyMonitor { KeyMonitor() }

    func updateNSView(_ view: KeyMonitor, context: Context) {
        view.isActive = isActive
        view.handle = handle
    }

    static func dismantleNSView(_ view: KeyMonitor, coordinator: ()) { view.stop() }

    final class KeyMonitor: NSView {
        var isActive: (() -> Bool)?
        var handle: ((TerminalSwitchInput) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.process(event) == true }
                return handled ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        }

        @objc private func windowResignedKey() { _ = handle?(.cancel) }

        private func process(_ event: NSEvent) -> Bool {
            guard let window, (event.window ?? NSApp.keyWindow) === window,
                  isActive?() == true else { return false }
            // A responder can move in a split before the workspace focus monitor updates the model.
            let pane = convert(visibleRect, to: nil)
            if !pane.isEmpty, let responder = window.firstResponder as? NSView,
               !responder.isHiddenOrHasHiddenAncestor, !responder.visibleRect.isEmpty,
               !pane.intersects(responder.convert(responder.visibleRect, to: nil)) {
                _ = handle?(.cancel)
                return false
            }
            let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
            if event.type == .flagsChanged {
                if !modifiers.contains(.control) { _ = handle?(.releaseControl) }
                return false
            }
            if event.keyCode == 48 && (modifiers == [.control] || modifiers == [.control, .shift]) {
                return handle?(.cycle(modifiers.contains(.shift) ? -1 : 1)) == true
            }
            guard modifiers.subtracting([.control, .shift]).isEmpty else { return false }
            switch event.keyCode {
            case 36, 76: return handle?(.accept) == true
            case 53: return handle?(.cancel) == true
            case 125: return handle?(.move(1)) == true
            case 126: return handle?(.move(-1)) == true
            default: return handle?(.otherKey) == true
            }
        }
    }
}
