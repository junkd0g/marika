import AppKit
import MarikaCore
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.conversationIsVisible) private var conversationIsVisible
    @Bindable var session: SessionController

    @State private var highlightedCommand = 0
    @State private var isConfirmingBypass = false
    @State private var showsAgentSettings = false
    @State private var showsContext = false
    @State private var isDropTargeted = false
    @State private var isRoutingMessage = false
    @State private var routingError: String?

    @State private var pendingImages = 0
    @State private var imageError: String?

    private var capabilities: AgentCapabilities? { model.capabilities[session.meta.agent] }
    private var modelWorkflow: ModelWorkflow { model.workspace.modelWorkflow(for: session.meta) }
    private var modelID: String? {
        model.workspace.preferences.resolvedModel(for: session.meta.agent, workflow: modelWorkflow,
                                                 explicit: session.meta.model) ?? session.reportedModel
    }
    private var selectedModel: ModelOption? {
        let models = capabilities?.models ?? []
        return models.first { $0.id == modelID }
            ?? models.first(where: \.isDefault) ?? models.first
    }
    private var trimmedDraft: String { session.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool {
        #if MARIKA_APP_STORE
        guard model.allowsStoreSharing else { return false }
        #endif
        if session.meta.agent == .gemini, session.isBusy, !trimmedDraft.hasPrefix("@") { return false }
        return (!trimmedDraft.isEmpty || !session.draftImages.isEmpty || session.draftFiles.contains(where: \.included))
            && (isAgentAvailable || trimmedDraft.hasPrefix("@")) && !isRoutingMessage && pendingImages == 0
            && (session.pendingApproval == nil || !trimmedDraft.isEmpty)
    }

    /// An agent that isn't set up can't answer, and a message sent to one would lock the session
    /// to it. Unknown status counts as available so a slow check never blocks typing.
    private var isAgentAvailable: Bool {
        if session.meta.agentTask?.workspace?.status == .discarded { return false }
        return model.canMessage(session.meta.agent)
    }

    private var placeholder: String {
        if session.meta.agent == .gemini, session.isBusy { return "Draft your next message…" }
        if session.pendingApproval != nil { return "Or tell the agent what to do instead…" }
        if session.isBusy { return "Add to this turn…" }
        if intent == .ask { return "Ask a question about your project…" }
        if intent == .plan { return "Describe the change to plan…" }
        return session.hasStarted ? "Ask a follow-up, or @mention an agent…" : "Ask anything, or describe a task…"
    }

    /// Commands matching the `/word` being typed.
    private var commandMatches: [SlashCommand] {
        guard session.draft.hasPrefix("/"), !session.draft.contains(" "), !session.draft.contains("\n") else { return [] }
        let prefix = session.draft.dropFirst().lowercased()
        let commands = capabilities?.commands ?? []
        return Array(commands.filter { $0.name.lowercased().hasPrefix(prefix) }.prefix(7))
    }

    private var mentionMatches: [SessionMeta] {
        guard session.draft.hasPrefix("@"), !session.draft.contains(where: { $0.isWhitespace }) else { return [] }
        return Array(ProjectChat.agents(in: session.meta.projectID, sessions: model.workspace.sessions,
                                       matching: String(session.draft.dropFirst())).prefix(6))
    }

    var body: some View {
        VStack(spacing: 8) {
            #if MARIKA_APP_STORE
            if !model.allowsStoreSharing { StoreSharingControl() }
            #endif
            editorPanel
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    Text("Return to send · ⇧ Return for a new line")
                    Text("↩ Send · ⇧↩ New line")
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if session.meta.hasDraft {
                    Label("Draft", systemImage: "pencil.line").fixedSize()
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
        .onChange(of: session.draft) { _, _ in highlightedCommand = 0; routingError = nil }
        .confirmationDialog(
            "Run without any approval checks?", isPresented: $isConfirmingBypass, titleVisibility: .visible
        ) {
            Button("Bypass Checks", role: .destructive) { setMode(.bypass) }
        } message: {
            Text("The agent will run any command and change any file without asking. Only use this in a disposable environment.")
        }
    }

    private var notificationControl: some View {
        let enabled = model.workspace.preferences.taskNotifications ?? true
        return Menu {
            Toggle("Task notification banners", isOn: Binding(
                get: { model.workspace.preferences.taskNotifications ?? true },
                set: { value in model.setPreferences { $0.taskNotifications = value } }
            ))
            Text("Applies to all tasks while Marika is in the background.")
        } label: {
            Image(systemName: enabled ? "bell" : "bell.slash")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Task notifications")
        .help("Task notifications are " + (enabled ? "on" : "off"))
    }

    private var editorPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.isBusy {
                HStack(spacing: 8) {
                    Text(session.progressLabel).lineLimit(1).help(session.progressLabel)
                    Spacer(minLength: 0)
                    WorkTiming(start: session.turnStartedAt, last: session.lastProgressAt)
                    notificationControl
                }
                .font(.caption).foregroundStyle(.secondary)
                .help("You can switch views. Keep Marika running to continue. Press Escape to stop.")
                if session.watchingGitHubActions {
                    HStack {
                        Text("You can switch views. Keep Marika running to continue.")
                        if let url = session.activeRunURL { Link("View run", destination: url) }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            if let queued = session.meta.queuedAgent {
                HStack(alignment: .firstTextBaseline) {
                    Label("\(queued.shortName) takes over after this turn.", systemImage: "clock")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Cancel switch") { session.cancelAgentSwitch() }
                }.font(.system(size: 12))
            }
            if let running = session.runningMode, running != session.meta.mode {
                pendingModeNotice(running: running)
            }
            if !commandMatches.isEmpty {
                commandList
            }
            if !mentionMatches.isEmpty { mentionList }
            if let routingError {
                Text(routingError).font(.system(size: 11)).foregroundStyle(Theme.attention).textSelection(.enabled)
            }
            if pendingImages > 0 { ProgressView("Adding image…").controlSize(.small) }
            if let imageError { Text(imageError).font(.caption).foregroundStyle(Theme.attention) }
            if !session.draftImages.isEmpty {
                attachments
                if session.pendingApproval != nil {
                    Text("Images stay in your draft while you answer this approval.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if session.draftFiles.contains(where: \.included) {
                fileAttachments
            }
            ComposerTextView(
                text: $session.draft, placeholder: placeholder,
                isActive: conversationIsVisible && !isRoutingMessage && pendingImages == 0 && !showsContext,
                minimumHeight: session.hasStarted ? 44 : 68,
                focusToken: [session.id, model.composerFocusRequest],
                onSubmit: { submit() }, onPasteImage: { data in addImage(data: data) }, onKey: { key in handleKey(key) }
            )
            .fixedSize(horizontal: false, vertical: true)

            controls
            if !session.hasStarted, let project = model.project(for: session.meta) {
                HStack(spacing: 7) {
                    Image(systemName: "folder")
                    Text(project.name).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("Project workspace").foregroundStyle(.tertiary)
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .padding(.top, 14).padding(.bottom, 2)
                .overlay(alignment: .top) { Rectangle().fill(Theme.hairline.opacity(0.6)).frame(height: 1).padding(.top, 4) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .background { RoundedRectangle(cornerRadius: Theme.composerRadius).fill(Theme.composer).shadow(color: .black.opacity(0.07), radius: 8, y: 3) }
        .overlay { RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous).strokeBorder(Theme.hairline) }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
    }

    /// The row gives up detail as the column narrows, so it can never force the window wider.
    /// A running Codex turn can't change policy, so the menu's new value isn't in force yet.
    private func pendingModeNotice(running: ApprovalMode) -> some View {
        let agent = session.meta.agent
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "clock").foregroundStyle(Theme.attention)
            Text("This turn keeps running as \(running.title(for: agent)). \(session.meta.mode.title(for: agent)) starts with your next message.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Stop Now") { session.interrupt() }
                .controlSize(.small)
        }
    }

    private var intent: ChatIntent { session.meta.chatIntent ?? .build }

    private var intentMenu: some View {
        Menu {
            ForEach(ChatIntent.allCases, id: \.self) { choice in
                Button { session.setChatIntent(choice) } label: {
                    menuLabel(choice.rawValue, isSelected: intent == choice)
                }.help(choice.guidance)
            }
            Divider()
            Text("Guides the next message. Permissions stay separate.")
        } label: { Text(intent.rawValue).fontWeight(.medium) }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(session.pendingApproval != nil)
        .help(intent.guidance + " This is a prompt instruction. Permissions stay separate.")
        .accessibilityLabel("Chat intent, " + intent.rawValue)
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                attachmentButton
                intentMenu
                agentSettings
                Spacer(minLength: 4)
                modeMenu
                contextButton
                sendControls
            }
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    attachmentButton
                    intentMenu
                    Spacer(minLength: 4)
                    contextButton
                    sendControls
                }
                HStack(spacing: 6) {
                    agentSettings
                    Spacer(minLength: 4)
                    modeMenu
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
    }

    private var contextButton: some View {
        Button { showsContext.toggle() } label: {
            HStack(spacing: 5) {
                if let usage = session.context {
                    ContextRing(usage: usage)
                } else {
                    Image(systemName: "list.bullet.rectangle")
                }
                Text("Context")
                if session.meta.needsProviderContext == true {
                    Circle().fill(Theme.action).frame(width: 5, height: 5).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 5)
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Context")
        .help(session.meta.needsProviderContext == true ? "Review the provider handoff" : "See what Marika includes with the next message")
        .popover(isPresented: $showsContext, arrowEdge: .bottom) {
            ComposerContextPreview(session: session, isMention: trimmedDraft.hasPrefix("@"))
        }
        #if DEBUG
            .background(DebugViewMarker(name: "composer-context"))
        #endif
    }

    private var fileAttachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(session.draftFiles.filter(\.included)) { file in
                    Button { showsContext = true } label: {
                        Label(file.path, systemImage: "doc")
                            .font(.caption).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 210)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(file.label)
                }
            }
        }
    }

    private var agentSettings: some View {
        let provider = session.meta.agent.shortName
        let name = modelID.map { model.modelName($0, for: session.meta.agent) } ?? selectedModel?.name
        return Button { showsAgentSettings.toggle() } label: {
            HStack(spacing: 4) {
                Text(provider).fixedSize()
                if let name {
                    Text("· " + name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 116, alignment: .leading)
                }
                Image(systemName: "chevron.down").font(.system(size: 9))
            }.fixedSize(horizontal: true, vertical: false).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Choose a provider, model, reasoning effort and speed")
        .background(SpaceContentMarker(name: "composer-agent-settings"))
        .popover(isPresented: $showsAgentSettings, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Provider") { agentMenu }
                if !(capabilities?.models ?? []).isEmpty || modelID != nil {
                    LabeledContent("Model") { modelMenu }
                }
                if !(selectedModel?.efforts ?? []).isEmpty {
                    LabeledContent("Reasoning") { effortMenu }
                }
                if session.meta.agent == .codex {
                    LabeledContent("Speed") { speedMenu }
                }
            }.frame(minWidth: 260).padding(16)
        }
    }

    private var attachmentButton: some View {
        Button(action: chooseImages) { Image(systemName: "plus").frame(width: 22, height: 24) }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel("Attach images").help("Attach images")
    }

    @ViewBuilder
    private var agentMenu: some View {
        Group {
            Menu {
                Section(session.isBusy ? "Switch after this turn" : "Provider") {
                    ForEach(AgentKind.availableProviders) { agent in
                        Button {
                            model.setAgent(agent, for: session.id)
                        } label: {
                            if agent == (session.meta.queuedAgent ?? session.meta.agent) {
                                Label(agent.displayName, systemImage: "checkmark")
                            } else {
                                Text(agent.displayName)
                            }
                        }
                    }
                }
                if session.meta.queuedAgent != nil {
                    Divider()
                    Button("Cancel queued switch") { session.cancelAgentSwitch() }
                }
            } label: {
                Text(session.meta.agent.shortName)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(session.meta.agentTask?.workspace?.status == .discarded || session.meta.agentTask?.codeReviewRunID != nil)
            .accessibilityLabel("Provider: " + session.meta.agent.shortName)
            .help(session.isBusy ? "Queue a provider switch after this turn" : "Switch provider for the next message; conversation and workspace are kept")
        }
    }

    @ViewBuilder
    private var modelMenu: some View {
        let models = capabilities?.models ?? []
        if !models.isEmpty || modelID != nil {
            Menu {
                Button {
                    setModel(nil)
                } label: {
                    menuLabel(model.defaultModelLabel(for: session.meta.agent, workflow: modelWorkflow),
                              isSelected: session.meta.model == nil)
                }
                Divider()
                ForEach(models.filter { $0.id != "default" }) { option in
                    Button {
                        setModel(option.id)
                    } label: {
                        menuLabel(option.name, isSelected: session.meta.model == option.id)
                    }
                }
            } label: {
                Text(modelID.map { model.modelName($0, for: session.meta.agent) } ?? selectedModel?.name ?? "Default model")
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 155)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Model for " + session.meta.agent.shortName)
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var effortMenu: some View {
        let efforts = selectedModel?.efforts ?? []
        if !efforts.isEmpty {
            Menu {
                Button {
                    setEffort(nil)
                } label: {
                    menuLabel("Default", isSelected: session.meta.effort == nil)
                }
                Divider()
                ForEach(efforts, id: \.self) { effort in
                    Button {
                        setEffort(effort)
                    } label: {
                        menuLabel(Format.effort(effort), isSelected: session.meta.effort == effort)
                    }
                }
            } label: {
                Text((session.meta.effort ?? selectedModel?.defaultEffort).map(Format.effort) ?? "Effort")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("How hard the model thinks. Applies from your next message.")
        }
    }

    @ViewBuilder
    private var speedMenu: some View {
        if session.meta.agent == .codex {
            let options = selectedModel?.speedOptions ?? [.standard]
            let label = session.meta.serviceTier.map { tier in
                options.first { $0.id == ServiceTierOption.requestValue(tier) }?.name ?? ServiceTierOption.displayName(tier)
            } ?? "Default speed"
            let menu = Menu {
                Section("Speed") {
                    Button { setServiceTier(nil) } label: { menuLabel("Default speed", isSelected: session.meta.serviceTier == nil) }
                    Divider()
                    ForEach(options) { option in
                        Button { setServiceTier(option.id) } label: {
                            menuLabel(option.name, isSelected: session.meta.serviceTier.map(ServiceTierOption.requestValue) == option.id)
                        }
                        .help(option.detail)
                    }
                }
                Text("Applies to the next turn. Faster tiers may use more of your plan.")
            } label: {
                Label(label, systemImage: "bolt")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Speed: " + label)
            .help("Speed is separate from reasoning effort. Default follows your Codex settings; changes apply to the next turn.")
            #if DEBUG
                menu.background(DebugViewMarker(name: "composer-speed"))
            #else
                menu
            #endif
        }
    }

    private var modeMenu: some View {
        let agent = session.meta.agent
        return Menu {
            ForEach(agent.approvalModes) { mode in
                Button {
                    if mode == .bypass { isConfirmingBypass = true } else { setMode(mode) }
                } label: {
                    menuLabel(mode.title(for: agent), isSelected: session.meta.mode == mode)
                }
                .help(mode.summary(for: agent))
            }
        } label: {
            Label(session.meta.mode.title(for: agent), systemImage: session.meta.mode.symbol)
                .foregroundStyle(session.meta.mode == .bypass ? Color.red : .primary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(session.meta.agentTask?.codeReviewRunID != nil)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background((session.meta.mode == .bypass ? Color.red : Theme.action).opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
        .help(session.meta.mode.summary(for: agent))
    }

    @ViewBuilder
    private var sendControls: some View {
        if session.isBusy {
            Button {
                session.interrupt()
            } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .help("Stop (⌘.)")
        }
        if !session.isBusy || canSend {
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(canSend ? Theme.ink : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Send (Return)")
            #if DEBUG
                .background(DebugViewMarker(name: "composer-send"))
            #endif
        }
    }

    @ViewBuilder
    private func menuLabel(_ title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    // MARK: Slash commands

    private var commandList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(commandMatches.enumerated()), id: \.element.id) { index, command in
                Button {
                    accept(command)
                } label: {
                    HStack(spacing: 10) {
                        Text("/\(command.name)")
                            .font(Theme.code)
                        Text(command.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        index == highlightedCommand ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func accept(_ command: SlashCommand) {
        session.draft = "/\(command.name) "
    }

    private var mentionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("MESSAGE AN AGENT").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).padding(6)
            ForEach(Array(mentionMatches.enumerated()), id: \.element.id) { index, agent in
                Button { acceptMention(agent) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "at").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(agent.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Text(ProjectChat.handle(for: agent)).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(agent.agent.shortName).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .padding(8).contentShape(Rectangle())
                    .background(index == highlightedCommand ? Color.accentColor.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain)
            }
        }
    }

    private func acceptMention(_ agent: SessionMeta) {
        session.draft = "@" + ProjectChat.handle(for: agent) + " "
    }

    private func handleKey(_ key: ComposerTextView.Key) -> Bool {
        let mentions = mentionMatches
        if !mentions.isEmpty {
            switch key {
            case .up: highlightedCommand = max(0, highlightedCommand - 1)
            case .down: highlightedCommand = min(mentions.count - 1, highlightedCommand + 1)
            case .tab: acceptMention(mentions[min(highlightedCommand, mentions.count - 1)])
            case .escape: session.draft = ""
            }
            return true
        }
        let matches = commandMatches
        if key == .escape {
            // Handled here because a focused text view would otherwise offer word completions.
            if !matches.isEmpty {
                session.draft = ""
            } else if let approval = session.pendingApproval {
                session.answer(approval, with: .deny)
            } else if session.isBusy {
                session.interrupt()
            }
            return true
        }
        guard !matches.isEmpty else { return false }
        switch key {
        case .up:
            highlightedCommand = max(0, highlightedCommand - 1)
        case .down:
            highlightedCommand = min(matches.count - 1, highlightedCommand + 1)
        case .tab:
            accept(matches[min(highlightedCommand, matches.count - 1)])
        case .escape:
            break
        }
        return true
    }

    // MARK: Actions

    private func submit() {
        if !mentionMatches.isEmpty {
            acceptMention(mentionMatches[min(highlightedCommand, mentionMatches.count - 1)])
            return
        }
        if !commandMatches.isEmpty, !session.draft.contains(" ") {
            let command = commandMatches[min(highlightedCommand, commandMatches.count - 1)]
            if session.draft != "/\(command.name)" {
                accept(command)
                return
            }
        }
        guard canSend else { return }
        if trimmedDraft.hasPrefix("@") {
            let input = UserInput(text: trimmedDraft, images: session.draftImages, contextFiles: session.draftFiles)
            isRoutingMessage = true
            Task {
                defer { isRoutingMessage = false }
                do { try await model.sendChatMention(input, from: session.id) }
                catch { routingError = error.localizedDescription }
            }
            return
        }
        if let approval = session.pendingApproval {
            guard !trimmedDraft.isEmpty else { return }
            session.answer(approval, with: .denyWithFeedback(trimmedDraft))
        } else {
            session.send(UserInput(text: trimmedDraft, images: session.draftImages, contextFiles: session.draftFiles), intent: intent)
            session.draftImages = []
            session.draftFiles = []
        }
        session.draft = ""
    }

    private func setModel(_ id: String?) {
        var settings = session.meta.settings
        settings.model = id
        // Effort levels differ by model, and a stale one would be rejected.
        let models = capabilities?.models ?? []
        let resolved = model.workspace.preferences.resolvedModel(for: session.meta.agent, workflow: modelWorkflow, explicit: id)
        let chosen = models.first { $0.id == resolved } ?? models.first(where: \.isDefault) ?? models.first
        if let effort = settings.effort, chosen?.efforts.contains(effort) == false { settings.effort = nil }
        if let tier = settings.serviceTier, chosen?.speedOptions.contains(where: { $0.id == ServiceTierOption.requestValue(tier) }) == false {
            settings.serviceTier = nil
        }
        session.update(settings: settings)
    }

    private func setEffort(_ effort: String?) {
        var settings = session.meta.settings
        settings.effort = effort
        session.update(settings: settings)
    }

    private func setServiceTier(_ tier: String?) {
        var settings = session.meta.settings
        settings.serviceTier = tier
        session.update(settings: settings)
    }

    private func setMode(_ mode: ApprovalMode) {
        var settings = session.meta.settings
        settings.mode = mode
        session.update(settings: settings)
    }

    // MARK: Images

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(session.draftImages) { image in
                    AttachmentThumbnail(attachment: image, size: 52)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                session.draftImages.removeAll { $0 == image }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove image attachment")
                            .offset(x: 5, y: -5)
                        }
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
            .padding(.bottom, 2)
        }
        .scrollIndicators(.hidden)
        .frame(height: 62)
    }

    private func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(addImage(url:))
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        for provider in files {
            pendingImages += 1
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                let reason = error?.localizedDescription
                Task { @MainActor in
                    defer { pendingImages -= 1 }
                    if let url { addImage(url: url) }
                    else { imageError = reason ?? "Couldn’t read the dropped file." }
                }
            }
        }
        return !files.isEmpty
    }

    private func addImage(url: URL) {
        let storage = model.store.images
        addAttachment { try await storage.copy(from: url) }
    }

    private func addImage(data: Data) {
        let storage = model.store.images
        addAttachment { try await storage.savePNG(data) }
    }

    private func addAttachment(_ copy: @escaping () async throws -> ImageAttachment) {
        pendingImages += 1
        imageError = nil
        Task {
            defer { pendingImages -= 1 }
            do {
                let attachment = try await copy()
                session.draftImages.append(attachment)
            } catch { imageError = "Couldn’t attach the image. " + error.localizedDescription }
        }
    }
}

struct AttachmentThumbnail: View {
    let attachment: ImageAttachment
    let size: CGFloat
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: attachment.path) {
            let url = URL(fileURLWithPath: attachment.path), pixels = Int(ceil(size * 3))
            let image = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary)
            }.value
            if !Task.isCancelled { thumbnail = image }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline)
        }
    }
}

/// How full the conversation's context window is.
private struct ContextRing: View {
    let usage: ContextUsage

    private var color: Color {
        usage.fraction > 0.85 ? .red : usage.fraction > 0.65 ? Theme.attention : .secondary
    }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.02, usage.fraction))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .help(
            "\(Int((usage.fraction * 100).rounded()))% of context used "
                + "(\(Format.tokens(usage.usedTokens)) of \(Format.tokens(usage.maxTokens)))")
    }
}
