import Foundation

/// Counts reported by a provider. Input includes cache reads/writes; cache reads are a subset.
public struct ModelUsage: Codable, Equatable, Sendable {
    public var model: String?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var cachedInputTokens: Int?
    public var costUSD: Double?

    public init(model: String? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil,
                cachedInputTokens: Int? = nil, costUSD: Double? = nil) {
        self.model = model
        self.inputTokens = inputTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.outputTokens = outputTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.cachedInputTokens = cachedInputTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.costUSD = costUSD.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    public var totalTokens: Int { (inputTokens ?? 0) + (outputTokens ?? 0) }
    public var hasTokens: Bool { inputTokens != nil || outputTokens != nil }

    public func since(_ previous: Self?) -> Self {
        func delta(_ value: Int?, _ before: Int?) -> Int? {
            value.map { $0 >= (before ?? 0) ? $0 - (before ?? 0) : $0 }
        }
        return Self(model: model, inputTokens: delta(inputTokens, previous?.inputTokens),
                    outputTokens: delta(outputTokens, previous?.outputTokens),
                    cachedInputTokens: delta(cachedInputTokens, previous?.cachedInputTokens),
                    costUSD: costUSD.map { $0 >= (previous?.costUSD ?? 0) ? $0 - (previous?.costUSD ?? 0) : $0 })
    }
}

/// Persisted with the result, so changing a chat's provider/model cannot rewrite its history.
public struct TurnUsage: Codable, Equatable, Sendable {
    public var agent: AgentKind
    public var conversationID: String?
    public var model: String?
    public var models: [ModelUsage]
    public var cumulative: Bool

    public init(agent: AgentKind, conversationID: String? = nil, model: String? = nil,
                models: [ModelUsage] = [], cumulative: Bool = false) {
        self.agent = agent; self.conversationID = conversationID; self.model = model
        self.models = models; self.cumulative = cumulative
    }
}

public struct UsageRecord: Identifiable, Sendable {
    public var id: String
    public var turnID: String
    public var sessionID: UUID
    public var projectID: UUID
    public var date: Date
    public var agent: AgentKind?
    public var amount: ModelUsage
}

public struct UsageHistory: Sendable {
    public var records: [UsageRecord] = []
    public var unreadableConversations = 0
    public init() {}

    public static func records(session: SessionMeta, items: [TranscriptItem]) -> [UsageRecord] {
        let switched = items.contains {
            if case .notice(let notice) = $0.content { return notice.text.hasPrefix("Switched to ") }
            return false
        }
        var result: [UsageRecord] = []
        var seen = Set<String>()
        var previousModels: [String: [String: ModelUsage]] = [:]
        var previousCosts: [String: Double] = [:]
        var legacySeen = false
        for item in items {
            guard case .turnEnd(let summary) = item.content, seen.insert(item.id).inserted else { continue }
            let usage = summary.usage
            let agent = usage?.agent ?? (switched ? nil : session.agent)
            let key = (agent?.rawValue ?? "unknown") + ":" + (usage?.conversationID ?? "legacy")
            let totalCost = summary.totalCostUSD.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let priorCost = previousCosts[key] ?? previousCosts[(agent?.rawValue ?? "unknown") + ":legacy"]
            let cost = totalCost.map { $0 >= (priorCost ?? 0) ? $0 - (priorCost ?? 0) : $0 }
            if let totalCost, totalCost > 0 || priorCost == nil { previousCosts[key] = totalCost }
            let models = usage?.models ?? []
            let priorModels = previousModels[key]
            var amounts: [ModelUsage]
            if !models.isEmpty, !(usage?.cumulative == true && priorModels == nil && legacySeen) {
                amounts = models.map { value in
                    usage?.cumulative == true ? value.since(priorModels?[value.model ?? ""]) : value
                }
            } else {
                // Older transcripts lack model attribution. Never assign their history to the
                // model currently selected in the composer, or duplicate a first cumulative snapshot.
                amounts = [ModelUsage(model: usage?.model, inputTokens: summary.inputTokens,
                                      outputTokens: summary.outputTokens, costUSD: cost)]
            }
            if usage?.cumulative == true {
                // A crash can produce an all-zero result; it must not erase the last baseline.
                if priorModels == nil || models.contains(where: { $0.totalTokens > 0 || ($0.costUSD ?? 0) > 0 }) {
                    previousModels[key] = Dictionary(models.map { ($0.model ?? "", $0) }, uniquingKeysWith: { _, last in last })
                }
                let active = amounts.filter { $0.totalTokens > 0 || ($0.costUSD ?? 0) > 0 || (!$0.hasTokens && $0.costUSD == nil) }
                if !active.isEmpty { amounts = active }
                else { amounts = [ModelUsage(model: usage?.model, inputTokens: summary.inputTokens, outputTokens: summary.outputTokens, costUSD: cost)] }
            }
            if usage == nil { legacySeen = true }
            let turnID = session.id.uuidString + "/" + item.id
            for (index, amount) in amounts.enumerated() {
                result.append(UsageRecord(id: turnID + "/\(index)", turnID: turnID, sessionID: session.id,
                                          projectID: session.projectID, date: item.date, agent: agent, amount: amount))
            }
        }
        return result
    }
}

public enum UsagePeriod: String, CaseIterable, Identifiable, Sendable {
    case week = "7 days", month = "30 days", quarter = "90 days", all = "All time"
    public var id: Self { self }
    public var days: Int? {
        switch self { case .week: 7; case .month: 30; case .quarter: 90; case .all: nil }
    }
}

public struct UsageTotals: Sendable {
    public var turns = 0
    public var inputTokens = 0
    public var outputTokens = 0
    public var cachedInputTokens = 0
    public var costUSD = 0.0
    public var tokenTurns = 0
    public var costTurns = 0
    public var inputTurns = 0
    public var outputTurns = 0
    public var cacheTurns = 0
    public var totalTokens: Int { inputTokens + outputTokens }

    public init(records: [UsageRecord]) {
        turns = Set(records.map(\.turnID)).count
        tokenTurns = Set(records.filter { $0.amount.hasTokens }.map(\.turnID)).count
        costTurns = Set(records.filter { $0.amount.costUSD != nil }.map(\.turnID)).count
        inputTurns = Set(records.filter { $0.amount.inputTokens != nil }.map(\.turnID)).count
        outputTurns = Set(records.filter { $0.amount.outputTokens != nil }.map(\.turnID)).count
        cacheTurns = Set(records.filter { $0.amount.cachedInputTokens != nil }.map(\.turnID)).count
        for record in records {
            inputTokens += record.amount.inputTokens ?? 0
            outputTokens += record.amount.outputTokens ?? 0
            cachedInputTokens += record.amount.cachedInputTokens ?? 0
            costUSD += record.amount.costUSD ?? 0
        }
    }
}

public struct UsageDay: Identifiable, Sendable {
    public var date: Date
    public var totals: UsageTotals
    public var id: Date { date }
}

public struct UsageModelComparison: Identifiable, Sendable {
    public var agent: AgentKind?
    public var model: String?
    public var totals: UsageTotals
    public var id: String { (agent?.rawValue ?? "unknown") + ":" + (model ?? "") }
}

public struct UsageReport: Sendable {
    public var records: [UsageRecord]
    public var totals: UsageTotals
    public var days: [UsageDay]
    public var models: [UsageModelComparison]

    public init(history: UsageHistory, period: UsagePeriod, projectIDs: Set<UUID>? = nil,
                agent: AgentKind? = nil, now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let start = period.days.flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: today) }
        records = history.records.filter { record in
            record.date <= now && (start == nil || record.date >= start!)
                && (projectIDs == nil || projectIDs!.contains(record.projectID))
                && (agent == nil || record.agent == agent)
        }
        totals = UsageTotals(records: records)
        let grouped = Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
        let firstDay = start ?? grouped.keys.min() ?? today
        var days: [UsageDay] = []
        var day = firstDay
        while day <= today {
            days.append(UsageDay(date: day, totals: UsageTotals(records: grouped[day] ?? [])))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        }
        self.days = days
        models = Dictionary(grouping: records) { ( $0.agent?.rawValue ?? "unknown") + ":" + ($0.amount.model ?? "") }
            .values.map { rows in
                UsageModelComparison(agent: rows[0].agent, model: rows[0].amount.model, totals: UsageTotals(records: rows))
            }.sorted { $0.totals.totalTokens == $1.totals.totalTokens ? $0.id < $1.id : $0.totals.totalTokens > $1.totals.totalTokens }
    }
}
