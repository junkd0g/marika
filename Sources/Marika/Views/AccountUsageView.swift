import MarikaCore
import SwiftUI

/// Plan limits apply to the active provider login across all spaces.
struct AccountUsageView: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Account limits").font(.headline)
                Spacer(minLength: 8)
                Button { Task { await model.refreshAgents(force: true) } } label: {
                    if model.isRefreshingAgents { ProgressView().controlSize(.small) }
                    else { Label("Refresh limits", systemImage: "arrow.clockwise").labelStyle(.iconOnly) }
                }
                .disabled(model.isRefreshingAgents)
                .help("Refresh account limits")
                .accessibilityLabel("Refresh account limits")
            }
            if model.signedInUsageProviders.isEmpty {
                Text(model.isRefreshingAgents ? "Checking sign-in…" : "No signed-in providers.")
                    .foregroundStyle(.secondary)
            } else if compact {
                ViewThatFits(in: .vertical) {
                    cards.fixedSize(horizontal: false, vertical: true)
                    ScrollView { cards }
                }
                .frame(maxHeight: 440)
            } else {
                cards
            }
        }
        .padding(compact ? 16 : 0)
        .frame(width: compact ? 350 : nil, alignment: .leading)
        .task { await model.refreshAgents() }
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.signedInUsageProviders) { agent in
                if model.rateLimits[agent]?.windows.isEmpty == false {
                    accountCard(agent)
                } else {
                    HStack(spacing: 10) {
                        Text(agent.shortName).font(.headline)
                        Text(model.limitSummary(for: agent)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if let reset = model.rateLimits[agent]?.resetsAt, reset > Date() {
                            Text("Resets \(Format.reset(reset))").font(.caption)
                        }
                    }.workspaceCard(padding: 12)
                    #if DEBUG
                    .background(DebugViewMarker(name: "account-limit-" + agent.rawValue))
                    #endif
                }
            }
        }
    }

    private func accountCard(_ agent: AgentKind) -> some View {
        let status = model.statuses[agent]
        let snapshot = model.rateLimits[agent]
        return VStack(alignment: .leading, spacing: 10) {
            Text(agent.shortName).font(.system(size: 13, weight: .semibold))
            if let account = status?.account, !account.isEmpty {
                Text(account).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(account)
            }
            if let plan = status?.plan, !plan.isEmpty {
                Text(plan).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let snapshot {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 216), spacing: 22, alignment: .topLeading)], spacing: 14) {
                    ForEach(snapshot.windows) { window in meter(window) }
                }
            }
            if let snapshot, !snapshot.windows.isEmpty, snapshot.isExhausted, (snapshot.resetsAt ?? .distantFuture) > Date() {
                Text("Limit reached").font(.caption).foregroundStyle(Theme.attention)
            }
            if let observed = snapshot?.measuredAt {
                Text("Last read \(observed.formatted(.relative(presentation: .named)))")
                    .font(.caption2).foregroundStyle(.secondary)
                    .help(observed.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        #if DEBUG
        .background(DebugViewMarker(name: "account-limit-" + agent.rawValue))
        #endif
    }

    private func meter(_ window: RateLimitWindow) -> some View {
        let expired = window.resetsAt.map { $0 <= Date() } ?? false
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.label).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(expired ? "Awaiting refresh" : window.remainingFraction.formatted(.percent.precision(.fractionLength(0))) + " left")
                    .monospacedDigit().fixedSize()
            }.font(.callout.weight(.medium))
            if !expired {
                ProgressView(value: window.remainingFraction)
                    .tint(window.remainingFraction < 0.1 ? .red : window.remainingFraction < 0.3 ? Theme.attention : Theme.action)
                    .controlSize(.small)
                    .accessibilityLabel(window.label + " remaining")
                if let reset = window.resetsAt {
                    Text("Resets \(Format.reset(reset))").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension AppModel {
    func limitSummary(for agent: AgentKind) -> String {
        if agent == .claude, workspace.preferences.claudeBilling == .apiKey { return "API billing" }
        guard let snapshot = rateLimits[agent] else { return "Limits unavailable" }
        let now = Date()
        if snapshot.isExhausted, snapshot.resetsAt.map({ $0 > now }) ?? true { return "Limit reached" }
        let current = snapshot.windows.filter { $0.resetsAt.map { $0 > now } ?? true }
        guard let remaining = current.map(\.remainingFraction).min() else { return "Awaiting refresh" }
        return remaining.formatted(.percent.precision(.fractionLength(0))) + " left"
    }
}
