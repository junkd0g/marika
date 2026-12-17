import SwiftUI

struct ProjectListView: View {
    @Environment(AppState.self) private var state
    let open: (UUID) -> Void
    let newChat: (UUID) -> Void

    var body: some View {
        List {
            Section { PocketConnectionStatus() }
            if let error = state.error { Section { Text(error).font(.callout).foregroundStyle(.red) } }
            if let snapshot = state.snapshot {
                ForEach(snapshot.projects) { project in
                    Section {
                        let chats = snapshot.chats.filter { $0.projectID == project.id }
                        ForEach(chats) { chat in Button { open(chat.id) } label: { ChatRow(chat: chat) }.tint(.primary).accessibilityLabel(chat.title) }
                        Button { newChat(project.id) } label: { Label("New conversation", systemImage: "plus.bubble") }
                            .disabled(!state.connected)
                    } header: { Text(project.name) }
                }
                if snapshot.projects.isEmpty { ContentUnavailableView("No shared projects", systemImage: "folder", description: Text("Choose projects in Marika’s Pocket settings on your Mac.")) }
            }
        }.navigationTitle("Projects").refreshable { await state.refresh() }
            .toolbar { Text("Marika Pocket").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
    }
}
struct ChatRow: View {
    let chat: PocketChat
    var projectName: String?
    var detail: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: chat.phase == "waitingForUser" ? "hand.raised" : chat.phase == "idle" ? "bubble.left.and.bubble.right" : "waveform")
                .foregroundStyle(chat.phase == "waitingForUser" ? Color.orange : pocketTint).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text(chat.title).font(.headline).lineLimit(2)
                Text([projectName, detail ?? chat.activity ?? chat.provider].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }.padding(.vertical, 6)
    }
}

struct ConversationView: View {
    @Environment(AppState.self) private var state
    let sessionID: UUID
    @State private var stopping = false
    @State private var following = true
    @State private var dragging = false
    @State private var awayFromBottom = false
    @State private var showsReview = false
    @State private var reviewApproval = false
    @State private var hasNewReply = false

    private var text: Binding<String> {
        Binding(get: { state.draft(for: sessionID) }, set: { state.setDraft($0, for: sessionID) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let conversation = state.conversation, conversation.chat.id == sessionID {
                let latestReply = conversation.messages.last { $0.role == "assistant" }
                HStack(spacing: 7) {
                    Circle().fill(state.connected ? .green : .orange).frame(width: 7, height: 7)
                    Text(state.connected ? conversation.chat.provider : state.connectionLabel).font(.caption)
                    Spacer()
                    if state.connected { Text("Live").font(.caption2.weight(.medium)) }
                    else if let last = state.lastRefresh { Text("Last synced ") + Text(last, style: .relative) }
                }.foregroundStyle(.secondary).padding(.horizontal).padding(.vertical, 8)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(PocketTranscriptRow.build(conversation.messages, outgoing: state.visibleOutgoing, live: state.isWorking)) { row in
                                switch row {
                                case .message(let message):
                                    if message.id == state.visibleOutgoing?.id {
                                        MessageView(message: message).opacity(state.sending ? 0.7 : 1)
                                            .accessibilityIdentifier("outgoing-message")
                                    } else { MessageView(message: message) }
                                case .reply(_, let messages, let live):
                                    PocketReplyCard(chat: conversation.chat, messages: messages, live: live)
                                }
                            }
                            if !state.isWorking && conversation.messages.isEmpty && state.visibleOutgoing == nil {
                                ContentUnavailableView("Start a conversation", systemImage: "bubble.left", description: Text("Messages run in this project on your Mac."))
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }.padding(16)
                    }
                    .onScrollPhaseChange { _, phase in
                        dragging = phase == .interacting || phase == .tracking || phase == .decelerating
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        max(0, geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height)
                    } action: { _, distance in
                        awayFromBottom = distance > 90
                        if dragging {
                            following = distance <= 8
                            if following { hasNewReply = false }
                        }
                        else if following && distance > 1 { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("conversation-transcript")
                    .onChange(of: latestReply, initial: true) { previous, current in
                        if following { proxy.scrollTo("bottom", anchor: .bottom) }
                        else if current != nil, previous != current { hasNewReply = true }
                    }
                    .onChange(of: conversation.revision) { _, _ in if following { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: state.visibleOutgoing?.id) { _, value in
                        if value != nil { following = true; hasNewReply = false; proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if awayFromBottom {
                            Button {
                                following = true; hasNewReply = false
                                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                            } label: {
                                Label(hasNewReply ? "New reply below" : "Latest", systemImage: "arrow.down").font(.caption.bold()).padding(10)
                            }.background(.regularMaterial, in: Capsule()).padding(12).accessibilityIdentifier("latest-message")
                        }
                    }
                }
                if let approval = conversation.approval {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(approval.title, systemImage: "hand.raised.fill").font(.headline)
                        ScrollView { Text(approval.detail).font(.caption).textSelection(.enabled) }.frame(maxHeight: 130)
                        HStack {
                            Button("Deny", role: .destructive) { Task { await state.action("approval", decision: "deny") } }
                            Spacer()
                            if approval.canApprove { Button("Allow once") { Task { await state.action("approval", decision: "allow") } }.buttonStyle(.borderedProminent) }
                            else if approval.plan != nil || approval.questions != nil {
                                Button("Review…") { reviewApproval = true }.buttonStyle(.borderedProminent)
                            }
                            else { Text("Answer on your Mac").font(.caption).foregroundStyle(.secondary) }
                        }
                    }.padding().background(Color.orange.opacity(0.1)).disabled(!state.connected)
                }
            } else { Spacer(); ProgressView("Opening conversation…"); Spacer() }
            if let error = state.error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal) }
            HStack(alignment: .bottom, spacing: 12) {
                TextField("Message your agent…", text: text, axis: .vertical).lineLimit(1...6).padding(12).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18)).accessibilityIdentifier("message-agent")
                    .disabled(state.sending)
                Button {
                    let value = text.wrappedValue, connectionID = state.connectionID
                    Task {
                        if await state.send(value), state.connectionID == connectionID, text.wrappedValue == value {
                            text.wrappedValue = ""
                        }
                    }
                } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)) }
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.isWorking
                              || state.conversation?.chat.id != sessionID || !state.connected)
                    .accessibilityLabel("Send message").accessibilityIdentifier("send-message")
            }.padding(12).background(.bar)
            if !state.connected && !text.wrappedValue.isEmpty {
                Text("Draft kept on this iPhone").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 6)
            }
        }.navigationTitle(state.conversation?.chat.id == sessionID ? state.conversation?.chat.title ?? "Conversation" : "Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if state.isWorking { Button("Stop", role: .destructive) { stopping = true }.disabled(!state.connected) }
                Button("Review", systemImage: "doc.text.magnifyingglass") { showsReview = true }.disabled(state.conversation == nil)
            }
            .confirmationDialog("Stop this agent on your Mac?", isPresented: $stopping) { Button("Stop agent", role: .destructive) { Task { await state.action("stop") } } }
            .sheet(isPresented: $showsReview) {
                if let id = state.conversation?.chat.id { PocketReviewView(sessionID: id) }
            }
            .sheet(isPresented: $reviewApproval) {
                if let approval = state.conversation?.approval { PocketApprovalReview(approval: approval).id(approval.id) }
            }
    }
}

private struct PocketApprovalReview: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let approval: PocketApproval
    @State private var selections: [String: [String]] = [:]
    @State private var custom: [String: String] = [:]
    private var answers: [String: [String]] {
        var result = selections
        for question in approval.questions ?? [] {
            let answer = custom[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !answer.isEmpty { result[question.id] = question.multiple ? (result[question.id] ?? []) + [answer] : [answer] }
        }
        return result
    }
    var body: some View {
        NavigationStack {
            Form {
                if let plan = approval.plan {
                    Text(plan).textSelection(.enabled)
                }
                ForEach(approval.questions ?? []) { question in
                    Section(question.title) {
                        Text(question.prompt)
                        ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                            Button {
                                let current = selections[question.id] ?? []
                                if current.contains(option.answer) {
                                    selections[question.id] = current.filter { $0 != option.answer }
                                } else {
                                    selections[question.id] = question.multiple ? current + [option.answer] : [option.answer]
                                    if !question.multiple { custom[question.id] = nil }
                                }
                            } label: {
                                Label(option.label, systemImage: selections[question.id]?.contains(option.answer) == true ? "checkmark.circle.fill" : "circle")
                            }
                            if !option.detail.isEmpty { Text(option.detail).font(.caption).foregroundStyle(.secondary) }
                        }
                        if question.freeText {
                            TextField("Your answer", text: Binding(get: { custom[question.id] ?? "" }, set: { custom[question.id] = $0 }))
                        }
                    }
                }
            }
            .navigationTitle(approval.title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { for question in approval.questions ?? [] { selections[question.id] = question.defaults } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(approval.plan == nil ? "Send answers" : "Approve plan") {
                        let payload = answers
                        Task {
                            await state.action("approval", decision: approval.plan == nil ? "answers" : "plan",
                                               answers: payload, plan: approval.plan, approvalID: approval.id)
                            if state.error == nil { dismiss() }
                        }
                    }
                    .disabled((approval.questions ?? []).contains { !$0.optional && (answers[$0.id] ?? []).isEmpty })
                }
            }
        }
    }
}

private struct PocketReviewView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let sessionID: UUID
    @State private var review: PocketReview?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let review {
                    if let commit = review.baseCommit { Text("Base \(commit)").font(.caption.monospaced()).textSelection(.enabled) }
                    ForEach(review.plans) { item in DisclosureGroup(item.title) { Text(item.body).textSelection(.enabled) } }
                    ForEach(review.checks) { item in DisclosureGroup(item.title) { Text(item.body).font(.caption.monospaced()).textSelection(.enabled) } }
                    if !review.changedFiles.isEmpty {
                        Section("Changed files") { ForEach(review.changedFiles, id: \.self) { Text($0).font(.caption.monospaced()) } }
                    }
                    if let diff = review.diff, !diff.isEmpty {
                        Section("Diff") {
                            Text(diff).font(.caption.monospaced()).textSelection(.enabled)
                            if review.diffTruncated { Text("Open the full diff on your Mac.").foregroundStyle(.secondary) }
                        }
                    }
                    if review.plans.isEmpty && review.checks.isEmpty && review.changedFiles.isEmpty {
                        Text("No plans, checks or finished changes are available for this conversation.").foregroundStyle(.secondary)
                    }
                } else if let error { Text(error).foregroundStyle(.secondary) }
                else { ProgressView("Loading review…") }
            }
            .navigationTitle("Review")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                do { review = try await state.review(sessionID) }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}

private enum PocketTranscriptRow: Identifiable {
    case message(PocketMessage)
    case reply(id: String, messages: [PocketMessage], live: Bool)

    var id: String {
        switch self {
        case .message(let message): message.id
        case .reply(let id, _, _): id
        }
    }

    static func build(_ messages: [PocketMessage], outgoing: PocketMessage?, live: Bool) -> [Self] {
        var rows: [Self] = []
        var replies: [PocketMessage] = []
        var boundary = "start"
        var hasAnswer = false
        func appendReply(live: Bool = false) {
            guard !replies.isEmpty || live else { return }
            rows.append(.reply(id: "reply-" + boundary, messages: replies, live: live))
            replies.removeAll()
            hasAnswer = false
        }
        for message in messages + (outgoing.map { [$0] } ?? []) {
            if message.role == "assistant" {
                if hasAnswer {
                    appendReply()
                    boundary = message.id
                }
                hasAnswer = true
                replies.append(message)
            } else if message.role == "tool" {
                replies.append(message)
            } else {
                appendReply()
                rows.append(.message(message))
                boundary = message.id
            }
        }
        appendReply(live: live)
        return rows
    }
}

private struct PocketReplyCard: View {
    @Environment(AppState.self) private var state
    let chat: PocketChat
    let messages: [PocketMessage]
    let live: Bool

    private var status: String {
        if state.sending { return "Sending…" }
        if !state.connected { return state.connectionLabel }
        if chat.phase == "waitingForUser" { return "Waiting for your approval" }
        if messages.last?.role == "assistant" { return "Writing reply" }
        return chat.activity ?? "Working…"
    }

    var body: some View {
        let tools = messages.filter { $0.role == "tool" }
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { provider; Spacer(minLength: 8); if live { progress } }
                VStack(alignment: .leading, spacing: 6) { provider; if live { progress } }
            }
            ForEach(messages.filter { $0.role == "assistant" }) { message in
                Text(message.text).textSelection(.enabled)
            }
            if !tools.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(tools) { Text($0.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                    }
                } label: {
                    Text("Activity · \(tools.count) \(tools.count == 1 ? "step" : "steps")").font(.caption)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
    }

    private var provider: some View {
        Label(chat.provider, systemImage: "sparkles").font(.caption.weight(.semibold))
    }

    private var progress: some View {
        Label(status, systemImage: chat.phase == "waitingForUser" ? "hand.raised" : "circle.fill")
            .font(.caption).foregroundStyle(chat.phase == "waitingForUser" ? Color.orange : pocketTint)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(.quaternary, in: Capsule())
            .accessibilityIdentifier("live-reply-status")
    }
}

private struct MessageView: View {
    let message: PocketMessage
    private var isUser: Bool { message.role == "user" }
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 6) {
                if !isUser { Text(message.role == "assistant" ? "MARIKA" : message.role.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                Text(message.text).font(message.role == "tool" ? .system(.caption, design: .monospaced) : .body).textSelection(.enabled)
            }.padding(isUser ? 14 : 0)
                .background(isUser ? pocketTint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 18))
            if !isUser { Spacer(minLength: 0) }
        }.frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }
}
struct ActivityView: View {
    @Environment(AppState.self) private var state
    let open: (UUID) -> Void

    var body: some View {
        let chats = (state.snapshot?.chats ?? []).sorted { $0.updatedAt > $1.updatedAt }
        let waiting = chats.filter { $0.phase == "waitingForUser" }
        let running = chats.filter { $0.phase != "idle" && $0.phase != "waitingForUser" }
        let recent = chats.filter { $0.phase == "idle" }.prefix(12)
        List {
            Section { PocketConnectionStatus() }
            if let error = state.error, !state.connected {
                Section { Text(error).font(.callout).foregroundStyle(.secondary) }
            }
            if !waiting.isEmpty {
                Section("Waiting for you") {
                    ForEach(waiting) { row($0, detail: $0.activity ?? "Review in chat") }
                }
            }
            if !running.isEmpty {
                Section("Running") { ForEach(running) { row($0, detail: $0.activity ?? "Working…") } }
            }
            if !recent.isEmpty {
                Section("Recent chats") {
                    ForEach(recent) { row($0, detail: $0.updatedAt.formatted(.relative(presentation: .named))) }
                }
            }
            if chats.isEmpty && state.snapshot != nil {
                ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Open Projects to start a conversation on your Mac."))
            }
        }.navigationTitle("Activity").refreshable { await state.refresh() }
    }

    private func row(_ chat: PocketChat, detail: String) -> some View {
        Button { open(chat.id) } label: {
            ChatRow(chat: chat, projectName: state.snapshot?.projects.first { $0.id == chat.projectID }?.name, detail: detail)
        }.tint(.primary).accessibilityLabel(chat.title).accessibilityHint(detail)
    }
}

private struct PocketConnectionStatus: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(state.connected ? .green : .orange).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(state.connection?.name ?? "Your Mac").font(.subheadline.bold())
                Text(state.connectionLabel)
                if let last = state.lastRefresh { Text("Last synced ") + Text(last, style: .relative) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
}
struct ConnectionView: View {
    @Environment(AppState.self) private var state
    @State private var disconnecting = false
    var body: some View {
        Form {
            Section { PocketConnectionStatus() }
            Section { Label(state.connection?.relay == nil ? "Direct encrypted connection" : "End-to-end encrypted relay", systemImage: "lock.shield"); Text("Your chats and agents stay on your Mac. Keep Marika open. Internet relay mode works over cellular and different networks.").font(.footnote).foregroundStyle(.secondary) }
            Section { Button("Disconnect this iPhone", role: .destructive) { disconnecting = true } }
        }.navigationTitle("Connection").confirmationDialog("Disconnect from your Mac?", isPresented: $disconnecting) { Button("Disconnect", role: .destructive) { state.disconnect() } }
    }
}
