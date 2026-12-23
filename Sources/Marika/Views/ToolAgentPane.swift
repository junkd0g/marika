import MarikaCore
import SwiftUI

struct ToolAgentButton: View {
    let kind: ToolAgentScope.Kind
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button("Agent", systemImage: "sparkles", action: action)
            .buttonStyle(WorkspaceButtonStyle(kind: isOpen ? .primary : .secondary, compact: true))
            .fixedSize()
            .help(isOpen ? "Close the agent in " + kind.title : "Open the agent in " + kind.title)
            #if DEBUG
            .background(DebugViewMarker(name: "tool-agent-open-" + kind.rawValue))
            #endif
    }
}

struct ToolAgentLayout<Content: View>: View {
    let project: Project
    let kind: ToolAgentScope.Kind
    let target: ToolAgentTarget?
    let isOpen: Bool
    var initialPrompt = ""
    var enableBrowserSharing: (() -> Void)? = nil
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let sideBySide = geometry.size.width >= 760
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
                if isOpen {
                    Rectangle().fill(Color(nsColor: .separatorColor))
                        .frame(width: sideBySide ? 1 : nil, height: sideBySide ? nil : 1)
                    ToolAgentPane(project: project, kind: kind, target: target, initialPrompt: initialPrompt,
                                  enableBrowserSharing: enableBrowserSharing, close: close)
                        .frame(width: sideBySide ? min(395, max(310, geometry.size.width * 0.37)) : nil,
                               height: sideBySide ? nil : min(360, geometry.size.height * 0.53))
                }
            }
        }
    }
}

private struct ToolAgentPane: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let kind: ToolAgentScope.Kind
    let target: ToolAgentTarget?
    let initialPrompt: String
    let enableBrowserSharing: (() -> Void)?
    let close: () -> Void
    @State private var startsNew = false
    @State private var prompt = ""
    @State private var launching = false
    @State private var error: String?

    private var current: SessionMeta? {
        guard !startsNew else { return nil }
        return model.workspace.sessions.last { $0.projectID == project.id && $0.agentTask?.toolAgentScope?.kind == kind }
    }

    var body: some View {
        let meta = current
        let session = meta.flatMap { model.controllers[$0.id] }
        let run = meta.flatMap { model.toolAgentRuns[$0.id] }
        VStack(spacing: 0) {
            header(meta: meta, canStartNew: meta != nil && session?.isBusy != true && run?.actionRunning != true && run?.proposal == nil)
            Divider()
            if let session {
                TranscriptView(session: session).id(session.id)
                if let approval = session.pendingApproval {
                    ScrollView {
                        ApprovalPanel(request: approval, session: session)
                    }.frame(maxHeight: 200).padding(.horizontal, 10)
                } else if let proposal = run?.proposal {
                    proposalCard(proposal, session: session, run: run)
                }
                if let message = run?.message {
                    Label(message, systemImage: "info.circle").font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                }
                if session.isBusy {
                    AgentProgressView(session: session).padding(.horizontal, 10).padding(.bottom, 6)
                }
            } else if meta != nil {
                Group {
                    if let id = meta?.id, model.unreadableTranscripts.contains(id) {
                        Text("The saved conversation couldn’t be opened.").foregroundStyle(.secondary)
                    } else { ProgressView().controlSize(.small) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(target == nil ? emptySelection : instruction)
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let session, kind == .browser, let browser = model.projectRuntimeTools[project.id]?.browser,
               let page = browser.ownedPage(for: session.id), browser.selectedPageID != page.id {
                Button("Show agent tab", systemImage: "arrow.up.right.square") { browser.selectedPageID = page.id }
                    .buttonStyle(WorkspaceButtonStyle(compact: true)).padding(.bottom, 8)
            }
            if let enableBrowserSharing {
                Button("Allow Browser sharing…", systemImage: "lock.open", action: enableBrowserSharing)
                    .buttonStyle(WorkspaceButtonStyle(compact: true)).padding(.bottom, 8)
                    #if DEBUG
                    .background(DebugViewMarker(name: "tool-agent-browser-sharing"))
                    #endif
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.attention)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 5)
            }
            if let session, run == nil {
                Text("Start a new task to act on the current selection.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                if session.meta.agentTask?.workspace != nil { reviewChanges(session).padding(.bottom, 10) }
            } else if meta == nil || session != nil {
                composer(session: session, run: run)
            }
        }
        .background(Theme.panel)
        .task(id: meta?.id) { if let id = meta?.id { await model.open(id) } }
        .onChange(of: initialPrompt, initial: true) { _, value in
            if !value.isEmpty, session?.isBusy != true, run?.actionRunning != true, run?.proposal == nil {
                startsNew = true
                prompt = value
                error = nil
            }
        }
        #if DEBUG
        .background(DebugViewMarker(name: "tool-agent-pane-" + kind.rawValue))
        #endif
    }

    private var emptySelection: String {
        switch kind {
        case .pipelines: "Select a workflow job to give the agent a target."
        case .api: "Select a request to give the agent a target."
        case .containers: "Select a workload to give the agent a target."
        case .browser: "Open a page in a Browser tab to give the agent a target."
        }
    }

    private var instruction: String {
        switch kind {
        case .pipelines: "Diagnose a failure, make a fix in an isolated worktree, or rerun the selected job."
        case .api: "Send this request or compare responses from two configured environments."
        case .containers: "Inspect workload status, events, and logs, or ask the agent to propose a restart."
        case .browser: "Ask about this page or give the agent a task. It opens its own tab to interact with the site."
        }
    }

    private func header(meta: SessionMeta?, canStartNew: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(Theme.action).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title + " Agent").font(.subheadline.bold())
                if let scope = meta?.agentTask?.toolAgentScope ?? target?.scope {
                    Text(scope.label).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(scope.label)
                }
            }
            Spacer(minLength: 4)
            if canStartNew {
                Button("New task", systemImage: "plus") {
                    startsNew = true
                    prompt = ""
                    error = nil
                }.buttonStyle(WorkspaceButtonStyle(compact: true)).fixedSize()
            }
            Button("Close agent", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly).buttonStyle(WorkspaceButtonStyle(compact: true)).help("Close agent")
        }.padding(12)
    }

    private func proposalCard(_ proposal: ToolAgentProposal, session: SessionController, run: ToolAgentRun?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(proposal.title, systemImage: "hand.raised").font(.callout.bold())
            Text(proposal.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button("Decline") {
                    run?.proposal = nil
                    run?.message = "Action declined."
                }.buttonStyle(WorkspaceButtonStyle(compact: true))
                Spacer()
                Button("Approve") { model.approveToolAction(proposal, session: session, project: project) }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
            }
        }.workspaceCard(padding: 10).padding(10)
    }

    private func reviewChanges(_ session: SessionController) -> some View {
        Button("Review changes", systemImage: "checklist") { model.reviewAgentID = session.id }
            .buttonStyle(WorkspaceButtonStyle(compact: true))
    }

    private func composer(session: SessionController?, run: ToolAgentRun?) -> some View {
        let busy = session?.isBusy == true
        let input = Binding(get: { session?.draft ?? prompt }, set: {
            if let session { session.draft = $0 } else { prompt = $0 }
        })
        let enabled = enableBrowserSharing == nil && !launching && !busy && run?.proposal == nil && run?.actionRunning != true && (session != nil || target != nil)
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            TextField(session == nil ? "What should the agent do?" : "Follow up…", text: input, axis: .vertical)
                .textFieldStyle(.workspace).lineLimit(1...3).disabled(!enabled)
            HStack {
                if let session, session.meta.agentTask?.workspace != nil, !busy { reviewChanges(session) }
                Spacer()
                if let session, busy {
                    Button("Stop", systemImage: "stop.fill") { session.interrupt() }
                        .buttonStyle(WorkspaceButtonStyle(kind: .destructive, compact: true))
                } else {
                    if launching { ProgressView().controlSize(.small) }
                    Button(session == nil ? "Run task" : "Send", systemImage: "arrow.up") { send(session) }
                        .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                        .disabled(!enabled || input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                        #if DEBUG
                        .background(DebugViewMarker(name: "tool-agent-send-" + kind.rawValue))
                        #endif
                }
            }
        }.padding(10)
    }

    private func send(_ session: SessionController?) {
        let text = (session?.draft ?? prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        error = nil
        if let session {
            session.draft = ""
            session.send(UserInput(text: text))
        } else if let target {
            launching = true
            Task {
                defer { launching = false }
                do {
                    _ = try await model.startToolAgent(target, project: project, prompt: text)
                    startsNew = false
                    prompt = ""
                } catch { self.error = error.localizedDescription }
            }
        }
    }
}
