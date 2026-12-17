import AppKit
import MarikaCore
import SwiftUI

/// An agent reply keeps its identity as activity arrives and the answer starts streaming.
enum TranscriptRow: Identifiable {
    case message(TranscriptItem)
    case reply(id: String, items: [TranscriptItem], isLive: Bool)

    var id: String {
        switch self {
        case .message(let item): item.id
        case .reply(let id, _, _): id
        }
    }

    func contains(_ itemID: String) -> Bool {
        if id == itemID { return true }
        if case .reply(_, let items, _) = self { return items.contains { $0.id == itemID } }
        return false
    }

    static func build(_ items: [TranscriptItem], isLive: Bool) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        var run: [TranscriptItem] = []
        var boundaryID = "start"
        var hasAnswer = false

        func flush(isLive: Bool = false) {
            guard !run.isEmpty || isLive else { return }
            rows.append(.reply(id: "reply-\(boundaryID)", items: run, isLive: isLive))
            run.removeAll()
            hasAnswer = false
        }

        for item in items where item.parentToolID == nil {
            switch item.content {
            case .tool(let call) where call.isInternal:
                continue
            case .assistant:
                if hasAnswer {
                    flush()
                    boundaryID = item.id
                }
                hasAnswer = true
                run.append(item)
            case .tool, .thinking:
                run.append(item)
            default:
                flush()
                rows.append(.message(item))
                boundaryID = item.id
            }
        }
        flush(isLive: isLive)
        return rows
    }
}

struct TranscriptView: View {
    @Environment(AppModel.self) private var model
    let session: SessionController

    /// Rows are laid out exactly rather than lazily. A lazy stack anchored to the bottom has to
    /// estimate the height of rows it hasn't built, and with rows this uneven it can land past
    /// them and show an empty page. Capping the rows keeps the exact layout cheap on long sessions.
    private static let pageSize = 80

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAwayFromBottom = false
    @State private var visibleRows = TranscriptView.pageSize
    @State private var historyWindowEnd: Int?
    @State private var highlightedItemID: String?
    @State private var hasNewReply = false
    /// Whether the view tracks the end of the conversation. Only the user can turn this off, by
    /// scrolling away. SwiftUI's bottom anchor isn't enough here: when rows settle their height
    /// the scroll view can snap back to the top, and asking for `.bottom` again does nothing
    /// because the position already says `.bottom`. So the view scrolls to a numeric offset.
    @State private var isFollowing = true
    @State private var isUserScrolling = false
    @State private var endOffset: CGFloat = 0

    private struct ScrollMetrics: Equatable {
        var offset: CGFloat
        var endOffset: CGFloat
    }

    var body: some View {
        let rows = TranscriptRow.build(session.items, isLive: session.isBusy)
        let latestReply = session.items.last { item in
            if case .assistant = item.content { return item.parentToolID == nil }
            return false
        }
        let children = Dictionary(grouping: session.items.filter { $0.parentToolID != nil }) { $0.parentToolID ?? "" }
        let createdTickets = Dictionary(grouping: model.workspace.spaces.flatMap(\.tickets).filter {
            $0.agentSource?.sessionID == session.id
        }) { $0.agentSource?.messageID ?? "" }
        let windowEnd = min(rows.count, historyWindowEnd ?? rows.count)
        let windowStart = max(0, windowEnd - visibleRows)

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if windowStart > 0 {
                    Button("Show earlier messages") { visibleRows += Self.pageSize }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity)
                }
                ForEach(rows[windowStart..<windowEnd]) { row in
                    Group {
                        switch row {
                        case .message(let item):
                            MessageRow(item: item, session: session, createdTickets: createdTickets[item.id] ?? [])
                        case .reply(_, let items, let isLive):
                            ReplyCard(items: items, children: children, session: session, isLive: isLive)
                        }
                    }
                    .background {
                        if highlightedItemID == row.id {
                            RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.1))
                                .padding(.horizontal, -8).padding(.vertical, -6)
                        }
                    }
                    .overlay {
                        if highlightedItemID == row.id {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                                .padding(.horizontal, -8).padding(.vertical, -6)
                        }
                    }
                    .id(row.id)
                    #if DEBUG
                        .background {
                            if highlightedItemID == row.id { DebugViewMarker(name: "chat-history-target") }
                        }
                    #endif
                }
                if windowEnd < rows.count {
                    Button("Show later messages") {
                        historyWindowEnd = min(rows.count, windowEnd + Self.pageSize)
                        visibleRows += Self.pageSize
                    }.buttonStyle(.link).font(.system(size: 12)).frame(maxWidth: .infinity)
                } else if !session.isBusy, let summary = TaskCompletionSummary(items: session.items) {
                    TaskResultsFooter(session: session, summary: summary).id(summary.finishedAt)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: Theme.transcriptWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollPhaseChange { _, phase in
            isUserScrolling = phase == .interacting || phase == .tracking || phase == .decelerating
        }
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(
                offset: geometry.contentOffset.y,
                endOffset: geometry.contentSize.height - geometry.containerSize.height)
        } action: { _, metrics in
            endOffset = metrics.endOffset
            let distance = metrics.endOffset - metrics.offset
            isAwayFromBottom = distance > 120
            if isUserScrolling || ScrollWheelActivity.shared.isRecent(in: model.windows.window(for: model.windowID)) {
                isFollowing = distance <= 8
                if isFollowing { hasNewReply = false }
            } else if isFollowing, distance > 1 {
                position.scrollTo(y: metrics.endOffset)
            }
        }
        .onChange(of: session.items.count) { _, _ in
            if case .user = session.items.last?.content { jumpToEnd() }
        }
        .onChange(of: latestReply) { _, reply in
            if !isFollowing, reply != nil { hasNewReply = true }
        }
        .overlay(alignment: .bottom) {
            if isAwayFromBottom || historyWindowEnd != nil {
                Button(action: jumpToEnd) {
                    Label(hasNewReply ? "New reply below" : "Latest", systemImage: "arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .floatingPanel(cornerRadius: 14)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                #if DEBUG
                    .background(DebugViewMarker(name: "transcript-latest"))
                #endif
            }
        }
        .animation(.easeOut(duration: 0.15), value: isAwayFromBottom)
        .onAppear { ScrollWheelActivity.shared.start() }
        .task(id: model.chatHistoryFocus?.requestID) {
            guard let focus = model.chatHistoryFocus, focus.sessionID == session.id,
                  let index = rows.firstIndex(where: { $0.contains(focus.itemID) }) else { return }
            let rowID = rows[index].id
            isFollowing = false
            historyWindowEnd = min(rows.count, index + Self.pageSize / 2)
            visibleRows = Self.pageSize
            highlightedItemID = rowID
            await Task.yield()
            if !Task.isCancelled { position.scrollTo(id: rowID, anchor: .center) }
        }
    }

    private func jumpToEnd() {
        historyWindowEnd = nil
        visibleRows = Self.pageSize
        highlightedItemID = nil
        hasNewReply = false
        if model.chatHistoryFocus?.sessionID == session.id { model.chatHistoryFocus = nil }
        isFollowing = true
        withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(y: endOffset) }
    }
}

private struct ReplyCard: View {
    let items: [TranscriptItem]
    let children: [String: [TranscriptItem]]
    let session: SessionController
    let isLive: Bool

    var body: some View {
        let activity = items.filter {
            switch $0.content {
            case .thinking, .tool: true
            default: false
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(Theme.action)
                    .frame(width: 25, height: 25)
                    .background(Theme.action.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                Text(session.meta.agent.shortName).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                if isLive {
                    WorkingIndicator(session: session, writing: items.last.map {
                        if case .assistant = $0.content { return true }
                        return false
                    } ?? false)
                }
            }
            ForEach(items) { item in
                if case .assistant(let text) = item.content {
                    AssistantMessage(text: text, session: session)
                }
            }
            if !activity.isEmpty {
                ActivityGroup(items: activity, children: children, projectID: session.meta.projectID, isLive: isLive)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline) }
    }
}

/// Notices the scroll wheel directly. A plain mouse wheel reports no scroll phase to SwiftUI, so
/// without this, anyone using a mouse would be pulled back to the end of a streaming answer.
@MainActor
final class ScrollWheelActivity {
    static let shared = ScrollWheelActivity()

    private var lastActivity = Date.distantPast
    private weak var lastWindow: NSWindow?
    private var monitor: Any?

    func isRecent(in window: NSWindow?) -> Bool {
        window != nil && window === lastWindow && Date().timeIntervalSince(lastActivity) < 0.3
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let moved = event.scrollingDeltaY != 0
            MainActor.assumeIsolated {
                if moved {
                    ScrollWheelActivity.shared.lastActivity = Date()
                    ScrollWheelActivity.shared.lastWindow = event.window
                }
            }
            return event
        }
    }
}

private struct MessageRow: View {
    @Environment(AppModel.self) private var model
    let item: TranscriptItem
    let session: SessionController
    let createdTickets: [SpaceTicket]
    private var agent: AgentKind { session.meta.agent }

    var body: some View {
        switch item.content {
        case .user(let text, let images):
            VStack(alignment: .trailing, spacing: 6) {
                UserMessage(text: text, images: images)
                    .help("You · " + item.date.formatted(date: .omitted, time: .shortened))
                ForEach(createdTickets) { ticket in
                    Button {
                        model.openTicket(ticket.id)
                    } label: {
                        Label(ticket.key + " · " + ticket.displayTitle, systemImage: "rectangle.3.group")
                            .lineLimit(1)
                    }
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                    .help("Open ticket \(ticket.key)")
                    .background(SpaceContentMarker(name: "chat-created-ticket-" + ticket.id.uuidString))
                }
            }
        case .notice(let notice):
            NoticeRow(notice: notice, agent: agent)
        case .turnEnd(let summary):
            TurnEndRow(summary: summary, showsCost: agent == .claude && model.workspace.preferences.claudeBilling == .apiKey)
        case .tool, .thinking, .assistant:
            EmptyView()
        }
    }

    private func messageHeader(_ sender: String) -> some View {
        HStack(spacing: 7) {
            Text(sender).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(item.date, format: .dateTime.hour().minute()).font(.system(size: 10)).foregroundStyle(.tertiary)
        }
    }
}

private struct UserMessage: View {
    let text: String
    let images: [ImageAttachment]

    var body: some View {
        HStack {
            Spacer(minLength: 72)
            VStack(alignment: .trailing, spacing: 6) {
                if !images.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(images) { image in
                            AttachmentThumbnail(attachment: image, size: 96)
                        }
                    }
                }
                if !text.isEmpty {
                    SelectableMessageText(text, markdown: false, fillsWidth: false)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(Theme.messageBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    CopyButton(text: text).accessibilityLabel("Copy your message")
                }
            }
        }
    }
}

private struct AssistantMessage: View {
    @Environment(AppModel.self) private var model
    let text: String
    let session: SessionController
    @State private var commandError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MarkdownView(text: text, onRunCommand: { command in
                do { try model.runChatCommand(command, sessionID: session.id) }
                catch { commandError = error.localizedDescription }
            }, runCommandsDisabled: session.isBusy, nativeSelection: true)
            CopyButton(text: text).accessibilityLabel("Copy entire reply")
        }
            .alert("Couldn't run command", isPresented: Binding(get: { commandError != nil }, set: { if !$0 { commandError = nil } })) {
                Button("OK") { commandError = nil }
            } message: { Text(commandError ?? "") }
    }
}

private struct NoticeRow: View {
    @Environment(AppModel.self) private var model
    let notice: Notice
    let agent: AgentKind

    private var color: Color {
        switch notice.level {
        case .info: .secondary
        case .warning: Theme.attention
        case .error: .red
        }
    }

    private var symbol: String {
        switch notice.level {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "exclamationmark.octagon"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(notice.text)
                .font(.system(size: 12.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if notice.action == .signIn {
                Button("Sign In…") { model.signIn(agent) }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(notice.level == .info ? 0.06 : 0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct TurnEndRow: View {
    let summary: TurnSummary
    /// On a subscription the figure isn't what the user pays, so it would only mislead.
    let showsCost: Bool

    private var label: String? {
        let duration = summary.durationMs.map(Format.duration(milliseconds:))
        switch summary.outcome {
        case .completed: return duration.map { "Finished in \($0)" }
        case .interrupted: return "Stopped"
        case .failed: return nil
        }
    }

    var body: some View {
        if let label {
            HStack(spacing: 6) {
                Text(label)
                if let output = summary.outputTokens, output > 0 {
                    Text("·")
                    Text("\(Format.tokens(output)) tokens out")
                }
                if showsCost, let cost = summary.totalCostUSD {
                    Text("·")
                    Text("\(Format.cost(cost)) this session")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
        }
    }
}

private struct WorkingIndicator: View {
    let session: SessionController
    let writing: Bool

    private var label: String {
        if session.phase == .waitingForUser { return "Waiting for you" }
        if writing { return "Writing reply" }
        return session.activity ?? "Working"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                if session.phase == .waitingForUser {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(label).lineLimit(1).help(label)
                if let start = session.turnStartedAt {
                    Text(Format.duration(seconds: max(0, context.date.timeIntervalSince(start).rounded())))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(session.phase == .waitingForUser ? Theme.attention : Theme.action)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((session.phase == .waitingForUser ? Theme.attention : Theme.action).opacity(0.10), in: Capsule())
        }
    }
}
