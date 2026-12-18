import Charts
import MarikaCore
import SwiftUI

struct UsageDashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var history = UsageHistory()
    @State private var loading = true
    @State private var error: String?
    @State private var period = UsagePeriod.month
    @State private var scope = "space"
    @State private var provider = "all"
    @State private var metric = "Tokens"
    @State private var selectedDate: Date?
    @State private var refresh = UUID()

    private struct Revision: Equatable {
        var sessions: [String]
        var refresh: UUID
    }
    private var revision: Revision {
        Revision(sessions: model.workspace.sessions.map { "\($0.id):\($0.updatedAt.timeIntervalSince1970)" }, refresh: refresh)
    }
    private var report: UsageReport {
        let ids: Set<UUID>?
        if scope == "all" { ids = nil }
        else if let id = UUID(uuidString: scope) { ids = [id] }
        else { ids = Set(model.spaceProjects.map(\.id)) }
        return UsageReport(history: history, period: period, projectIDs: ids, agent: AgentKind(rawValue: provider))
    }

    var body: some View {
        let report = report
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                AccountUsageView()
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Usage history").font(.headline)
                    filters
                }.workspaceCard(padding: 14)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.attention)
                }
                if history.unreadableConversations > 0 {
                    Label("\(history.unreadableConversations) saved conversations could not be read. Totals exclude them.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(Theme.attention)
                }
                if loading && history.records.isEmpty {
                    ProgressView("Reading local usage history…").frame(maxWidth: .infinity, minHeight: 250)
                } else if report.records.isEmpty {
                    ContentUnavailableView("No usage in this period", systemImage: "chart.bar.xaxis",
                        description: Text("Completed agent turns appear here. Try a longer period or choose All spaces."))
                        .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    summary(report.totals)
                    Text("Estimates cover only turns with reported costs. Your provider calculates subscription charges separately.")
                        .font(.callout).foregroundStyle(.secondary)
                    activity(report)
                    comparison(report.models)
                    Text("Based on saved conversations on this Mac. Older results may lack model data. Deleting a conversation removes its usage history.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(24).frame(maxWidth: 1150, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .task(id: revision) { await load() }
        .onChange(of: period) { _, _ in selectedDate = nil }
        #if DEBUG
            .background(DebugViewMarker(name: "usage-dashboard"))
        #endif
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Usage").font(.system(size: 26, weight: .semibold))
                Text("Understand your agent activity over time.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button { refresh = UUID() } label: { Label("Refresh history", systemImage: "arrow.clockwise") }
                .disabled(loading).accessibilityIdentifier("usage-refresh")
        }
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { periodPicker; scopePicker; providerPicker; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 12) {
                periodPicker
                HStack { scopePicker; providerPicker }
            }
        }
    }
    private var periodPicker: some View {
        Picker("Period", selection: $period) {
            ForEach(UsagePeriod.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: 290).accessibilityIdentifier("usage-period")
        #if DEBUG
            .background(DebugViewMarker(name: "usage-period"))
        #endif
    }
    private var scopePicker: some View {
        HStack(spacing: 8) {
            Text("Projects").foregroundStyle(.secondary)
            Menu {
                Picker("Projects", selection: $scope) {
                    Text("This space").tag("space")
                    Text("All spaces").tag("all")
                    Divider()
                    ForEach(model.spaceProjects) { Text($0.name).tag($0.id.uuidString) }
                }
            } label: {
                filterLabel(scope == "all" ? "All spaces" : model.spaceProjects.first { $0.id.uuidString == scope }?.name ?? "This space")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).accessibilityLabel("Project scope")
        }.frame(maxWidth: 250).accessibilityIdentifier("usage-projects")
    }
    private var providerPicker: some View {
        HStack(spacing: 8) {
            Text("Agent").foregroundStyle(.secondary)
            Menu {
                Picker("Agent", selection: $provider) {
                    Text("All agents").tag("all")
                    ForEach(AgentKind.allCases) { Text($0.shortName).tag($0.rawValue) }
                }
            } label: { filterLabel(AgentKind(rawValue: provider)?.shortName ?? "All agents") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).accessibilityLabel("Agent filter")
        }.frame(maxWidth: 180).accessibilityIdentifier("usage-provider")
    }
    private func filterLabel(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }.foregroundStyle(Theme.ink).padding(.horizontal, 8).padding(.vertical, 5)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
    }

    private func summary(_ totals: UsageTotals) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
            card("Tokens", value: totals.tokenTurns == 0 ? "—" : Format.tokens(totals.totalTokens),
                 detail: "\(totals.tokenTurns) of \(totals.turns) turns reported tokens", symbol: "number")
            card("Estimated cost", value: totals.costTurns == 0 ? "—" : Format.cost(totals.costUSD),
                 detail: "\(totals.costTurns) of \(totals.turns) turns reported cost", symbol: "dollarsign.circle")
            card("Agent turns", value: totals.turns.formatted(), detail: "Includes stopped and failed results", symbol: "bubble.left.and.bubble.right")
        }
        #if DEBUG
            .background(DebugViewMarker(name: "usage-total-turns-\(totals.turns)"))
        #endif
    }
    private func card(_ title: String, value: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).foregroundStyle(.secondary)
            Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func activity(_ report: UsageReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Daily activity").font(.headline)
                Spacer()
                Picker("Measure", selection: $metric) {
                    Text("Tokens").tag("Tokens")
                    Text("Cost").tag("Cost")
                    Text("Turns").tag("Turns")
                }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
                #if DEBUG
                    .background(DebugViewMarker(name: "usage-measure"))
                #endif
            }
            if (metric == "Cost" && report.totals.costTurns == 0) || (metric == "Tokens" && report.totals.tokenTurns == 0) {
                ContentUnavailableView(metric == "Cost" ? "No cost reported" : "No token counts recorded",
                    systemImage: metric == "Cost" ? "dollarsign.circle" : "number",
                    description: Text(metric == "Cost" ? "These results do not include cost estimates. Choose another measure to see recorded activity."
                                      : "Older conversations may not contain token counts. New agent results will appear here."))
                    .frame(height: 225)
            } else {
                Chart {
                    ForEach(report.days) { day in
                        if metric == "Tokens" {
                            BarMark(x: .value("Day", day.date, unit: .day), y: .value("Tokens", day.totals.inputTokens))
                                .foregroundStyle(by: .value("Kind", "Input"))
                            BarMark(x: .value("Day", day.date, unit: .day), y: .value("Tokens", day.totals.outputTokens))
                                .foregroundStyle(by: .value("Kind", "Output"))
                        } else {
                            BarMark(x: .value("Day", day.date, unit: .day),
                                    y: .value(metric, metric == "Cost" ? day.totals.costUSD : Double(day.totals.turns)))
                                .foregroundStyle(Theme.action)
                        }
                    }
                    if let selectedDate {
                        RuleMark(x: .value("Selected day", selectedDate, unit: .day))
                            .foregroundStyle(.secondary.opacity(0.5))
                    }
                }
                .chartForegroundStyleScale(["Input": Color.blue, "Output": Color.purple])
                .chartLegend(metric == "Tokens" ? .visible : .hidden)
                .chartXSelection(value: $selectedDate)
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 225)
                .accessibilityLabel("Daily \(metric.lowercased()) over \(period.rawValue.lowercased())")
            }
            if let selectedDate, let day = report.days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: selectedDate) }) {
                Text("\(day.date.formatted(date: .abbreviated, time: .omitted)) · \(day.totals.turns > 0 && day.totals.tokenTurns == 0 ? "Tokens unavailable" : Format.tokens(day.totals.totalTokens) + " tokens") · \(day.totals.costTurns == 0 ? "Cost unavailable" : Format.cost(day.totals.costUSD)) · \(day.totals.turns) turns")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(metric == "Cost" ? "Provider-reported estimates in USD. Select a day to inspect it. Dates use your local time zone."
                     : "Input includes cached tokens. Select a day to inspect it. Dates use your local time zone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func comparison(_ rows: [UsageModelComparison]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Models").font(.headline)
            Text("Compare recorded usage, sorted by total tokens.").font(.caption).foregroundStyle(.secondary)
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.model ?? "Unrecorded model").fontWeight(.medium).textSelection(.enabled)
                            Text(row.agent?.shortName ?? "Unrecorded agent").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Text(row.totals.tokenTurns == 0 ? "—" : "\(Format.tokens(row.totals.totalTokens)) tokens").monospacedDigit()
                        Text(row.totals.costTurns == 0 ? "—" : Format.cost(row.totals.costUSD))
                            .monospacedDigit().frame(minWidth: 72, alignment: .trailing)
                    }
                    Text(breakdown(row.totals))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if row.id != rows.last?.id { Divider().padding(.top, 5) }
                }
            }
        }.padding(18).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        #if DEBUG
            .background(DebugViewMarker(name: "usage-models"))
        #endif
    }

    private func breakdown(_ totals: UsageTotals) -> String {
        let input = totals.inputTurns == 0 ? "—" : Format.tokens(totals.inputTokens)
        let output = totals.outputTurns == 0 ? "—" : Format.tokens(totals.outputTokens)
        let cached = totals.cacheTurns == 0 ? "—" : Format.tokens(totals.cachedInputTokens)
        return "\(totals.turns) turns · \(input) input · \(output) output · \(cached) cached input"
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let result = try await model.store.usageHistory(in: model.workspace,
                liveTranscripts: model.controllers.mapValues(\.items))
            try Task.checkCancellation()
            history = result
            loading = false
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }
}
