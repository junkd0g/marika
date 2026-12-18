import MarikaCore
import SwiftUI

struct AttentionInboxView: View {
    @Environment(AppModel.self) private var model
    private var allSpaces: Bool {
        get { model.attentionScopeAllSpaces }
        nonmutating set { model.attentionScopeAllSpaces = newValue }
    }
    private var filter: String {
        get { model.attentionFilter }
        nonmutating set { model.attentionFilter = newValue }
    }
    @State private var query = ""
    private var scoped: [AttentionItem] {
        model.attentionItems.filter { allSpaces || model.project(id: $0.projectID)?.spaceID == model.selectedSpace.id }
    }
    private var visible: [AttentionItem] {
        scoped.filter {
            (filter == "All updates" || (filter == "Approvals" && ($0.kind == .approval || $0.kind == .input)) ||
             (filter == "Blockers" && ($0.kind == .blocked || $0.kind == .checks)) || (filter == "Review" && $0.kind == .review)) &&
            (query.isEmpty || [$0.title, $0.detail, model.project(id: $0.projectID)?.name ?? ""].joined(separator: " ").localizedStandardContains(query))
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            SpaceContentHeader(title: "Inbox", space: model.selectedSpace) {
                Text("\(scoped.count) \(scoped.count == 1 ? "update" : "updates")").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { scope; kind; Spacer(minLength: 0); search }
                VStack(spacing: 10) { HStack { scope; kind; Spacer(minLength: 0) }; search }
            }.padding(.horizontal, 24).padding(.vertical, 14)
            Divider()
            if scoped.isEmpty {
                ContentUnavailableView("You're all caught up", systemImage: "checkmark.circle", description:
                    Text(allSpaces ? "No approvals, blockers or results need your attention." : "No approvals, blockers or results need attention in this space. Check All spaces for other work."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SpaceContentMarker(name: "attention-empty"))
            } else if visible.isEmpty {
                ContentUnavailableView("No matching updates", systemImage: "line.3.horizontal.decrease", description: Text("Try another filter or search."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach([true, false], id: \.self) { decision in
                            let entries = visible.filter { ($0.kind == .approval || $0.kind == .input) == decision }
                            if !entries.isEmpty {
                                Text(decision ? "Needs a decision" : "Follow up").font(.headline).padding(.top, 6)
                                ForEach(entries) { item in row(item) }
                            }
                        }
                    }
                        .frame(maxWidth: 880).frame(maxWidth: .infinity).padding(24)
                }
            }
        }.background(Theme.canvas)
            .background(SpaceContentMarker(name: "attention-inbox"))
            .onChange(of: model.selectedSpace.id) { query = "" }
    }
    private var scope: some View {
        WorkspaceSelect(title: "Inbox scope", selection: Binding(get: { allSpaces }, set: { allSpaces = $0 }), options: [false, true],
            label: { $0 ? "All spaces" : "This space" }, symbol: "square.stack.3d.up", height: 36).frame(width: 152)
            .background(SpaceContentMarker(name: "attention-scope"))
    }
    private var kind: some View {
        WorkspaceSelect(title: "Update type", selection: Binding(get: { filter }, set: { filter = $0 }), options: ["All updates", "Approvals", "Blockers", "Review"],
            label: { $0 }, symbol: "line.3.horizontal.decrease", height: 36).frame(width: 158)
            .background(SpaceContentMarker(name: "attention-filter"))
    }
    private var search: some View {
        WorkspaceSearchField(placeholder: "Search updates", text: $query).frame(minWidth: 140, maxWidth: 280)
            .accessibilityLabel("Search attention updates")
    }
    private func row(_ item: AttentionItem) -> some View {
        let decision = item.kind == .approval || item.kind == .input
        return HStack(spacing: 12) {
            WorkspaceGlyph(name: symbol(item.kind), size: 32, tint: decision ? Theme.action : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.detail.isEmpty ? item.title : item.detail).font(.system(size: 13, weight: .semibold))
                    .lineLimit(2).help(item.detail).textSelection(.enabled)
                let project = model.project(id: item.projectID)
                let space = model.workspace.spaces.first { $0.id == project?.spaceID }
                Text([allSpaces ? space?.name : nil, project?.name, item.title, item.kind.rawValue].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout).lineLimit(1).foregroundStyle(.secondary).help(item.date.formatted())
            }
            Spacer(minLength: 0)
            Button(actionTitle(item)) { model.openAttentionItem(item) }
                .buttonStyle(WorkspaceButtonStyle(kind: decision ? .primary : .secondary, compact: true))
                .background(SpaceContentMarker(name: "attention-open-" + item.id.uuidString))
            if item.canDismiss {
                Button { model.dismissAttentionItem(item) } label: { Image(systemName: "xmark").frame(width: 22, height: 24) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                    .help("Dismiss until the state changes. The ticket and agent are kept.")
                    .background(SpaceContentMarker(name: "attention-dismiss-" + item.id.uuidString))
            }
        }.padding(12).background(decision ? Theme.selection : Theme.panel, in: RoundedRectangle(cornerRadius: 11))
            .background(SpaceContentMarker(name: "attention-item-" + item.id.uuidString))
    }
    private func actionTitle(_ item: AttentionItem) -> String {
        switch item.kind {
        case .approval: "Review approval"
        case .input: "Respond in chat"
        case .blocked: item.ticketID == nil ? "Open agent" : "Open ticket"
        case .checks: item.ticketID == nil ? "Review checks" : "Open ticket"
        case .review: item.ticketID == nil ? "Review result" : "Review ticket"
        }
    }
    private func symbol(_ kind: AttentionItem.Kind) -> String {
        switch kind {
        case .approval: "hand.raised"
        case .input: "questionmark.bubble"
        case .blocked: "exclamationmark.circle"
        case .checks: "checklist"
        case .review: "doc.text.magnifyingglass"
        }
    }
}
