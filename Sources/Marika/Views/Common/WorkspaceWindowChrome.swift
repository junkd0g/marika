import AppKit
import SwiftUI

struct FullScreenWindowActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.fullScreenTopInset > 0 {
            Divider()
            Button("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
                model.windows.window(for: model.windowID)?.toggleFullScreen(nil)
            }
            Button("Close Window", systemImage: "xmark") {
                if let window = model.windows.window(for: model.windowID) { model.windows.close(window) }
            }
        }
    }
}

/// The workspace supplies its own tabs and controls. NavigationSplitView can recreate
/// an empty native toolbar during layout/full-screen changes, so keep it hidden.
struct WorkspaceWindowChrome: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> ChromeView { ChromeView(model: model) }
    func updateNSView(_ view: ChromeView, context: Context) { view.apply() }
    static func dismantleNSView(_ view: ChromeView, coordinator: ()) { view.stopObserving() }

    final class ChromeView: NSView {
        private weak var model: AppModel?
        private weak var attachedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(model: AppModel) {
            self.model = model
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            attachedWindow = window
            // Joining a tab group can hide the second window from the other display.
            window.tabbingMode = .disallowed
            if let model { model.windows.attach(window, to: model) }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self, let window = self.attachedWindow, let model = self.model {
                        model.windows.attach(window, to: model)
                        model.windows.didFocus(window)
                    }
                }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self, let window = self.attachedWindow { self.model?.windows.detach(window) }
                }
            })
            for name in [NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didChangeScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        if let self, let window = self.attachedWindow, let model = self.model {
                            model.windows.savePlacement(of: model, in: window)
                        }
                    }
                })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.apply() }
            })
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification, NSWindow.didChangeScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.attachedWindow else { return }
                        self.apply()
                        self.updateFullScreenInset()
                        if name == NSWindow.didExitFullScreenNotification {
                            self.model?.windows.didExitFullScreen(window)
                        }
                    }
                })
            }
            apply()
            Task { @MainActor [weak self] in self?.updateFullScreenInset() }
        }

        func apply() {
            guard let window else { return }
            if window.toolbar?.isVisible == true { window.toolbar?.isVisible = false }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
        }

        private func updateFullScreenInset() {
            guard let window = attachedWindow, let model else { return }
            // The titlebar-less window extends behind the system menu bar in full screen.
            let inset = window.styleMask.contains(.fullScreen)
                ? max(24, NSApp.mainMenu?.menuBarHeight ?? 0, window.screen?.safeAreaInsets.top ?? 0)
                : 0
            if model.fullScreenTopInset != inset { model.fullScreenTopInset = inset }
        }
        func stopObserving() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            if let attachedWindow { model?.windows.detach(attachedWindow) }
            attachedWindow = nil
        }
    }
}
