import SwiftUI

struct ProjectListView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Circle().fill(state.connected ? .green : .orange).frame(width: 8, height: 8)
                    VStack(alignment: .leading) {
                        Text(state.connection?.name ?? "Your Mac").font(.subheadline.bold())
                        Text(state.connected ? "Live connection" : "Reconnecting…").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
            if let error = state.error { Section { Text(error).font(.callout).foregroundStyle(.red) } }
            if let snapshot = state.snapshot {
                ForEach(snapshot.projects) { project in
                    Section {
                        let chats = snapshot.chats.filter { $0.projectID == project.id }
                        ForEach(chats) { chat in Button { Task { await state.open(chat.id) } } label: { ChatRow(chat: chat) }.tint(.primary).accessibilityLabel(chat.title) }
                        Button { Task { await state.newChat(project.id) } } label: { Label("New conversation", systemImage: "plus.bubble") }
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
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: chat.phase == "idle" ? "bubble.left.and.bubble.right" : "sparkles").foregroundStyle(pocketTint).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text(chat.title).font(.headline).lineLimit(2)
                Text(chat.activity ?? "\(chat.provider) · \(chat.phase == "idle" ? "Ready" : chat.phase)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }.padding(.vertical, 6)
    }
}

struct ConversationView: View {
    @Environment(AppState.self) private var state
    @State private var text = ""
    @State private var stopping = false
    @State private var following = true
    @State private var dragging = false
    @State private var awayFromBottom = false
    @State private var showsReview = false
    @State private var reviewApproval = false

    var body: some View {
        VStack(spacing: 0) {
            if let conversation = state.conversation {
                HStack(spacing: 7) {
                    Circle().fill(state.connected ? .green : .orange).frame(width: 7, height: 7)
                    Text(state.connected ? conversation.chat.provider : "Reconnecting…").font(.caption)
                    Spacer()
                    if state.connected { Text("Live").font(.caption2.weight(.medium)) }
                }.foregroundStyle(.secondary).padding(.horizontal).padding(.vertical, 8)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(conversation.messages) { message in MessageView(message: message).id(message.id) }
                            if let outgoing = state.visibleOutgoing {
                                MessageView(message: outgoing).id(outgoing.id)
                                    .opacity(state.sending ? 0.7 : 1)
                                    .accessibilityIdentifier("outgoing-message")
                            }
                            if state.isWorking {
                                LiveReplyIndicator(connected: state.connected, sending: state.sending, chat: conversation.chat)
                            } else if conversation.messages.isEmpty && state.visibleOutgoing == nil {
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
                        if dragging { following = distance <= 8 }
                        else if following && distance > 1 { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("conversation-transcript")
                    .onChange(of: conversation.messages.last?.text, initial: true) { _, _ in
                        if following { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: conversation.revision) { _, _ in if following { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: state.visibleOutgoing?.id) { _, value in
                        if value != nil { following = true; proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if awayFromBottom {
                            Button { following = true; withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } } label: {
                                Label("Latest", systemImage: "arrow.down").font(.caption.bold()).padding(10)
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
                    }.padding().background(Color.orange.opacity(0.1))
                }
            } else { Spacer(); ProgressView("Opening conversation…"); Spacer() }
            if let error = state.error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal) }
            HStack(alignment: .bottom, spacing: 12) {
                TextField("Message your agent…", text: $text, axis: .vertical).lineLimit(1...6).padding(12).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18)).accessibilityIdentifier("message-agent")
                    .disabled(state.sending)
                Button {
                    let value = text; text = ""
                    Task { if !(await state.send(value)) && text.isEmpty { text = value } }
                } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)) }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.isWorking || state.conversation == nil)
                    .accessibilityLabel("Send message").accessibilityIdentifier("send-message")
            }.padding(12).background(.bar)
        }.navigationTitle(state.conversation?.chat.title ?? "Conversation").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if state.isWorking { Button("Stop", role: .destructive) { stopping = true } }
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

private struct LiveReplyIndicator: View {
    let connected: Bool
    let sending: Bool
    let chat: PocketChat
    private var label: String {
        if sending { return "Sending…" }
        if !connected { return "Reconnecting…" }
        if chat.phase == "waitingForUser" { return "Waiting for your approval" }
        return chat.activity ?? "Marika is replying…"
    }
    var body: some View {
        HStack(spacing: 10) {
            if chat.phase == "waitingForUser" && !sending {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            } else {
                TimelineView(.animation(minimumInterval: 0.25)) { timeline in
                    HStack(spacing: 4) {
                        ForEach(0..<3) { index in
                            Circle().fill(pocketTint).frame(width: 5, height: 5)
                                .opacity(Int(timeline.date.timeIntervalSinceReferenceDate * 3) % 3 == index ? 1 : 0.25)
                        }
                    }.accessibilityHidden(true)
                }
            }
            Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }.padding(.vertical, 6).accessibilityElement(children: .ignore).accessibilityLabel(label)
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
    @State private var selected: UUID?
    var body: some View {
        List {
            ForEach((state.snapshot?.chats ?? []).filter { $0.phase != "idle" }) { chat in
                Button { Task { await state.open(chat.id); selected = chat.id } } label: { ChatRow(chat: chat) }.tint(.primary)
            }
            if !(state.snapshot?.chats.contains { $0.phase != "idle" } ?? false) { ContentUnavailableView("All caught up", systemImage: "checkmark.circle", description: Text("Running agents and pending approvals appear here.")) }
        }.navigationTitle("Activity").refreshable { await state.refresh() }
            .navigationDestination(item: $selected) { _ in ConversationView() }
    }
}
struct ConnectionView: View {
    @Environment(AppState.self) private var state
    @State private var disconnecting = false
    var body: some View {
        Form {
            Section { Label(state.connection?.name ?? "Your Mac", systemImage: "desktopcomputer"); LabeledContent("Status", value: state.connected ? "Connected" : "Offline"); if let last = state.lastRefresh { LabeledContent("Last updated") { Text(last, style: .relative) } } }
            Section { Label(state.connection?.relay == nil ? "Direct encrypted connection" : "End-to-end encrypted relay", systemImage: "lock.shield"); Text("Your chats and agents stay on your Mac. Keep Marika open. Internet relay mode works over cellular and different networks.").font(.footnote).foregroundStyle(.secondary) }
            Section { Button("Disconnect this iPhone", role: .destructive) { disconnecting = true } }
        }.navigationTitle("Connection").confirmationDialog("Disconnect from your Mac?", isPresented: $disconnecting) { Button("Disconnect", role: .destructive) { state.disconnect() } }
    }
}
