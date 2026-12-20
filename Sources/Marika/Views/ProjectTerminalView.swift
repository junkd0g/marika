import AppKit
import Darwin
import MarikaCore
import SwiftUI
@preconcurrency import SwiftTerm

@MainActor @Observable final class ProjectTerminal {
    struct Shell: Identifiable {
        let id = UUID()
        let directory: URL
        let name: String
        let executable: String
        let view: SessionTerminalView
    }
    private(set) var shells: [Shell] = []
    private(set) var selected: UUID?
    private var recentIDs: [UUID] = []
    private var exitStatuses: [UUID: String] = [:]

    var current: Shell? { shells.first { $0.id == selected } }
    var recentShells: [Shell] { recentIDs.compactMap { id in shells.first { $0.id == id } } }

    func add(at directory: URL, name: String, environment: [String: String]) {
        start(executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-l"], directory: directory,
              name: name, environment: environment)
    }

    func run(_ command: ChatTerminalCommand, invocation: ChatTerminalCommand.Invocation, environment: [String: String]) {
        start(executable: invocation.executable, arguments: invocation.arguments, directory: invocation.directory,
              name: command.title, environment: environment, script: command.script)
    }

    func addRemote(arguments: [String], name: String, directory: URL, environment: [String: String]) {
        start(executable: URL(fileURLWithPath: "/usr/bin/ssh"), arguments: arguments, directory: directory,
              name: name, environment: environment)
    }

    private func start(executable: URL, arguments: [String], directory: URL, name: String,
                       environment: [String: String], script: String? = nil) {
        let view = SessionTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 350))
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        if let script {
            view.reportsExitInBuffer = true
            view.feed(text: "$ " + script.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n\r\n")
        }
        let shell = Shell(directory: directory, name: name, executable: executable.lastPathComponent, view: view)
        let id = shell.id
        view.onExit = { [weak self] status in self?.exitStatuses[id] = status }
        var env = environment
        env["TERM"] = "xterm-256color"
        view.startProcess(executable: executable.path, args: arguments,
                          environment: env.map { $0.key + "=" + $0.value }, currentDirectory: directory.path)
        shells.append(shell)
        select(shell.id)
    }

    func select(_ id: UUID, focus: Bool = false) {
        guard let shell = shells.first(where: { $0.id == id }) else { return }
        if focus { shell.view.requestFocus() }
        guard selected != id else { return }
        selected = id
        recentIDs.removeAll { $0 == id }
        recentIDs.insert(id, at: 0)
    }

    func status(for shell: Shell) -> String {
        exitStatuses[shell.id] ?? (shell.view.process.running ? "Running" : "Exited")
    }

    func close(_ id: UUID) {
        guard let shell = shells.first(where: { $0.id == id }) else { return }
        shell.view.onExit = nil
        let pid = shell.view.process.shellPid
        if pid > 0 && shell.view.process.running { kill(-pid, SIGHUP) }
        shell.view.terminate()
        shells.removeAll { $0.id == id }
        exitStatuses.removeValue(forKey: id)
        recentIDs.removeAll { $0 == id }
        if selected == id {
            selected = nil
            if let next = shells.last { select(next.id) }
        }
    }
    func shutdown() { for id in shells.map(\.id) { close(id) } }
    func output() -> String {
        guard let view = current?.view else { return "" }
        return String(String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).suffix(12000))
    }
    func send(_ command: String) { current?.view.process.send(data: Array((command + "\n").utf8)[...]) }
}

final class SessionTerminalView: LocalProcessTerminalView {
    var onExit: ((String) -> Void)?
    var reportsExitInBuffer = false
    private var focusWhenAttached = false

    func requestFocus() {
        focusWhenAttached = true
        focusIfAttached()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfAttached()
    }

    private func focusIfAttached() {
        guard focusWhenAttached, let window else { return }
        focusWhenAttached = false
        window.makeFirstResponder(self)
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        // SwiftTerm's forkpty backend reports the raw waitpid status.
        let result = exitCode.map { status in
            let signal = status & 0x7f
            return signal == 0 ? "Exit \((status >> 8) & 0xff)" : "Signal \(signal)"
        }
        onExit?(result ?? "Exited")
        if reportsExitInBuffer {
            feed(text: "\r\n[Command finished" + (result.map { " · " + $0.lowercased() } ?? "") + "]\r\n")
        }
    }
}

struct ProjectTerminalView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    var isVisible = true
    @State private var switcher: TerminalSwitchSelection?
    private var terminal: ProjectTerminal? { model.projectRuntimeTools[project.id]?.terminal }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(terminal?.shells ?? []) { shell in
                            Button(shell.name) { terminal?.select(shell.id) }
                                .tint(shell.id == terminal?.selected ? .accentColor : .secondary)
                            Button { terminal?.close(shell.id) } label: { Image(systemName: "xmark").font(.caption2) }.buttonStyle(.plain)
                        }
                    }
                }
                if let terminal, terminal.shells.count > 1 {
                    Button {
                        model.focusedPanels[project.id] = .terminal
                        terminal.current?.view.requestFocus()
                        switcher = TerminalSwitchSelection(highlighted: terminal.selected, opensOnRelease: false)
                    } label: {
                        Label("Switch shell", systemImage: "rectangle.on.rectangle").labelStyle(.iconOnly)
                    }
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                    .help("Switch shell (⌃Tab)")
                }
                Menu {
                    Button("Project shell") { terminal?.add(at: project.url, name: project.name, environment: model.gitEnvironment) }
                    ForEach(project.repositoryURLs.filter { $0 != project.url }, id: \.path) { url in
                        Button(url.lastPathComponent) { terminal?.add(at: url, name: url.lastPathComponent, environment: model.gitEnvironment) }
                    }
                    ForEach(model.sessions(in: project).filter { $0.agentTask?.workspace?.status != .discarded && $0.agentTask?.workspace != nil }) { session in
                        Button(session.title) {
                            if let path = session.agentTask?.workspace?.workingPath {
                                terminal?.add(at: URL(fileURLWithPath: path), name: session.title, environment: model.gitEnvironment)
                            }
                        }
                    }
                } label: { Label("New shell", systemImage: "plus") }.menuStyle(.borderlessButton).fixedSize().workspaceControl(height: 30)
                Button("Send output to chat") {
                    guard let text = terminal?.output(), !text.isEmpty, let session = model.selectedSession.flatMap({ model.controllers[$0.id] }) else { return }
                    session.draft += (session.draft.isEmpty ? "" : "\n\n") + "Terminal output\n```\n" + text + "\n```"
                    model.switchPanel(.conversation)
                    model.setSplit(.terminal)
                    model.openAgentChat(session.id)
                }.buttonStyle(WorkspaceButtonStyle(compact: true)).disabled(terminal?.current == nil || model.selectedSession == nil).help("Add output to the chat draft")
            }.controlSize(.small).padding(10)
            Divider()
            if let shell = terminal?.current {
                TerminalHost(view: shell.view, isActive: isVisible, directory: shell.directory, roots: project.repositoryURLs) { link, root, path in
                    model.openLocation(path: path, line: link.line, column: link.column, root: root)
                }.id(shell.id).padding(6).background(Color.black, in: RoundedRectangle(cornerRadius: 9)).padding(10)
                HStack(spacing: 10) {
                    Label(shell.executable, systemImage: "terminal").foregroundStyle(Theme.action)
                    Text(shell.directory.path).lineLimit(1).truncationMode(.middle).help("Starting directory")
                    Spacer()
                }.font(.caption.monospaced()).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 10)
            } else {
                ContentUnavailableView("Open a shell", systemImage: "terminal", description: Text("Use New shell to open a project or agent worktree shell."))
            }
        }
        .background(TerminalSwitchKeys(isActive: {
            isVisible && model.selectedSession?.projectID == project.id && model.commandPanel == .terminal
        }, handle: handleSwitchInput))
        .overlay {
            if let terminal, let switcher {
                ZStack {
                    Color.black.opacity(0.2).onTapGesture { self.switcher = nil }.accessibilityHidden(true)
                    TerminalSessionSwitcher(terminal: terminal, selection: switcher, select: selectShell).padding(10)
                }
            }
        }
        .onChange(of: model.commandPanel) { _, panel in if panel != .terminal { switcher = nil } }
        .onChange(of: terminal?.selected) { _, _ in switcher = nil }
        .onChange(of: terminal?.shells.count) { _, _ in switcher = nil }
        .task { model.ensureTerminal(for: project) }
    }

    private func selectShell(_ id: UUID) {
        switcher = nil
        terminal?.select(id, focus: true)
    }

    private func handleSwitchInput(_ input: TerminalSwitchInput) -> Bool {
        switch input {
        case .cycle(let offset):
            guard let terminal, terminal.shells.count > 1 else { return false }
            var selection = switcher ?? TerminalSwitchSelection(highlighted: terminal.selected, opensOnRelease: true)
            selection.opensOnRelease = true
            selection.move(offset, through: terminal.recentShells.map(\.id))
            switcher = selection
        case .move(let offset):
            guard let terminal, var selection = switcher else { return false }
            selection.move(offset, through: terminal.recentShells.map(\.id))
            switcher = selection
        case .releaseControl:
            guard let switcher, switcher.opensOnRelease, let id = switcher.highlighted else { return false }
            selectShell(id)
        case .accept:
            guard let id = switcher?.highlighted else { return false }
            selectShell(id)
        case .cancel:
            guard switcher != nil else { return false }
            switcher = nil
        case .otherKey:
            return switcher != nil
        }
        return true
    }
}

private struct TerminalHost: NSViewRepresentable {
    let view: LocalProcessTerminalView
    let isActive: Bool
    let directory: URL
    let roots: [URL]
    var open: (TerminalFileLink, URL, String) -> Void
    func makeCoordinator() -> TerminalFileNavigation { TerminalFileNavigation(view: view, directory: directory, roots: roots, open: open) }
    func makeNSView(context: Context) -> LocalProcessTerminalView { view }
    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        context.coordinator.roots = roots; context.coordinator.open = open
        context.coordinator.isActive = isActive
        if !isActive, let window = nsView.window, window.firstResponder === nsView { window.makeFirstResponder(nil) }
    }
    static func dismantleNSView(_ nsView: LocalProcessTerminalView, coordinator: TerminalFileNavigation) { coordinator.invalidate() }
}
