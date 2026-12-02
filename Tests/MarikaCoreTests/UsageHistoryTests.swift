import Foundation
import Testing
@testable import MarikaCore

struct UsageHistoryTests {
    private let date = Date(timeIntervalSince1970: 1_795_862_400)

    private func end(_ id: String, at date: Date? = nil, agent: AgentKind = .claude,
                     conversation: String = "one", models: [ModelUsage], cumulative: Bool = true) -> TranscriptItem {
        var summary = TurnSummary(outcome: .completed)
        summary.usage = TurnUsage(agent: agent, conversationID: conversation, model: "primary", models: models, cumulative: cumulative)
        return TranscriptItem(id: id, date: date ?? self.date, content: .turnEnd(summary))
    }

    @Test func cumulativeModelsAreDifferencedAndDuplicateResultsAreIgnored() {
        let session = SessionMeta(projectID: UUID(), agent: .claude)
        let a = end("a", models: [.init(model: "sonnet", inputTokens: 100, outputTokens: 20, cachedInputTokens: 60, costUSD: 0.2)])
        let b = end("b", models: [.init(model: "sonnet", inputTokens: 180, outputTokens: 30, cachedInputTokens: 110, costUSD: 0.3),
                                  .init(model: "haiku", inputTokens: 20, outputTokens: 4, costUSD: 0.01)])
        let rows = UsageHistory.records(session: session, items: [a, b, b])
        let total = UsageTotals(records: rows)
        #expect(rows.count == 3)
        #expect(total.turns == 2)
        #expect(total.inputTokens == 200 && total.outputTokens == 34 && total.cachedInputTokens == 110)
        #expect(abs(total.costUSD - 0.31) < 0.000001)
        #expect(rows[1].amount.inputTokens == 80)
    }

    @Test func conversationResetsAndUnchangedModelsDoNotLeakIntoLaterTurns() {
        let session = SessionMeta(projectID: UUID(), agent: .claude)
        let items = [end("a", models: [.init(model: "first", inputTokens: 100, costUSD: 1)]),
                     end("b", models: [.init(model: "first", inputTokens: 100, costUSD: 1), .init(model: "second", inputTokens: 30, costUSD: 0.2)]),
                     end("c", conversation: "new", models: [.init(model: "first", inputTokens: 20, costUSD: 0.1)])]
        let rows = UsageHistory.records(session: session, items: items)
        #expect(rows.count == 3)
        #expect(UsageTotals(records: rows).inputTokens == 150)
        #expect(rows[1].amount.model == "second")
    }

    @Test func zeroedCrashResultDoesNotResetCumulativeBaseline() {
        let session = SessionMeta(projectID: UUID(), agent: .claude)
        let items = [end("a", models: [.init(model: "sonnet", inputTokens: 100, costUSD: 1)]),
                     end("crash", models: [.init(model: "sonnet", inputTokens: 0, costUSD: 0)]),
                     end("b", models: [.init(model: "sonnet", inputTokens: 120, costUSD: 1.2)])]
        let total = UsageTotals(records: UsageHistory.records(session: session, items: items))
        #expect(total.inputTokens == 120)
        #expect(abs(total.costUSD - 1.2) < 0.000001)
    }

    @Test func oldHistoryKeepsUnknownModelsAndSubtractsCumulativeCost() {
        var session = SessionMeta(projectID: UUID(), agent: .claude, model: "current-model")
        let items = [TranscriptItem(id: "a", content: .turnEnd(TurnSummary(outcome: .completed, inputTokens: 10, totalCostUSD: 1))),
                     TranscriptItem(id: "b", content: .turnEnd(TurnSummary(outcome: .completed, inputTokens: 20, totalCostUSD: 1.5)))]
        let rows = UsageHistory.records(session: session, items: items)
        #expect(rows.allSatisfy { $0.amount.model == nil })
        #expect(UsageTotals(records: rows).costUSD == 1.5)
        session.agent = .codex
        let switched = items + [TranscriptItem(id: "switch", content: .notice(Notice(level: .info, text: "Switched to Codex. Your next message continues.")))]
        #expect(UsageHistory.records(session: session, items: switched).allSatisfy { $0.agent == nil })
    }

    @Test func firstDetailedSnapshotAfterLegacyHistoryDoesNotCountItAgain() {
        let session = SessionMeta(projectID: UUID(), agent: .claude)
        let legacy = TranscriptItem(id: "old", content: .turnEnd(TurnSummary(outcome: .completed, inputTokens: 100, totalCostUSD: 1)))
        var detailed = TurnSummary(outcome: .completed, inputTokens: 30, totalCostUSD: 1.3)
        detailed.usage = TurnUsage(agent: .claude, conversationID: "same", model: "sonnet",
                                  models: [.init(model: "sonnet", inputTokens: 130, costUSD: 1.3)], cumulative: true)
        let items = [legacy, TranscriptItem(id: "new", content: .turnEnd(detailed)),
                     end("next", conversation: "same", models: [.init(model: "sonnet", inputTokens: 150, costUSD: 1.5)])]
        let total = UsageTotals(records: UsageHistory.records(session: session, items: items))
        #expect(total.inputTokens == 150)
        #expect(abs(total.costUSD - 1.5) < 0.000001)
    }

    @Test func calendarFiltersRespectLocalDayAndFillMissingDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-03-30T12:00:00Z"))
        let project = UUID(), other = UUID()
        let session = SessionMeta(projectID: project, agent: .codex)
        var history = UsageHistory()
        history.records = UsageHistory.records(session: session, items: [
            end("outside", at: now.addingTimeInterval(-10 * 86400), agent: .codex, models: [.init(inputTokens: 999)], cumulative: false),
            end("inside", at: now.addingTimeInterval(-3600), agent: .codex, models: [.init(inputTokens: 10)], cumulative: false),
            end("future", at: now.addingTimeInterval(3600), agent: .codex, models: [.init(inputTokens: 999)], cumulative: false)
        ])
        history.records += UsageHistory.records(session: SessionMeta(projectID: other, agent: .claude),
                                               items: [end("other", at: now, models: [.init(inputTokens: 999)])])
        let report = UsageReport(history: history, period: .week, projectIDs: [project], agent: .codex, now: now, calendar: calendar)
        #expect(report.days.count == 7)
        #expect(report.totals.inputTokens == 10 && report.totals.turns == 1)
        #expect(report.days.last?.totals.inputTokens == 10)
        #expect(report.totals.costTurns == 0)
        #expect(report.days.dropLast().allSatisfy { $0.totals.turns == 0 })
    }

    @Test func historyUsesLiveResultsAndSurvivesReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store(root: root)
        let session = SessionMeta(projectID: UUID(), agent: .codex)
        let workspace = Workspace(sessions: [session])
        let a = end("a", agent: .codex, models: [.init(model: "codex", inputTokens: 10)], cumulative: false)
        let b = end("b", agent: .codex, models: [.init(model: "codex", inputTokens: 20)], cumulative: false)
        try await store.saveTranscript([a], for: session.id)
        let live = try await store.usageHistory(in: workspace, liveTranscripts: [session.id: [a, b]])
        #expect(UsageTotals(records: live.records).inputTokens == 30)
        let restored = try await Store(root: root).usageHistory(in: workspace)
        #expect(UsageTotals(records: restored.records).inputTokens == 10)
    }

    @Test func unreadableHistoryIsReportedAndNotOverwritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = SessionMeta(projectID: UUID(), agent: .codex)
        let path = root.appendingPathComponent("transcripts/\(session.id.uuidString).json")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: path)
        let history = try await Store(root: root).usageHistory(in: Workspace(sessions: [session]))
        #expect(history.unreadableConversations == 1 && history.records.isEmpty)
        #expect(try String(contentsOf: path, encoding: .utf8) == "broken")
    }

    @Test @MainActor func providerAndModelAttributionSurvivesSwitches() {
        let controller = SessionController(meta: SessionMeta(projectID: UUID(), agent: .claude, model: "sonnet")) { _ in IdleAgent() }
        controller.apply(.conversationStarted(id: "claude-session", model: "sonnet"))
        controller.apply(.turnFinished(TurnSummary(outcome: .completed, inputTokens: 12)))
        #expect(controller.switchAgent(to: .codex))
        controller.apply(.conversationStarted(id: "codex-thread", model: "codex-model"))
        controller.apply(.turnFinished(TurnSummary(outcome: .completed, inputTokens: 20)))
        let rows = UsageHistory.records(session: controller.meta, items: controller.items)
        #expect(rows.map(\.agent) == [.claude, .codex])
        #expect(rows.map(\.amount.model) == ["sonnet", "codex-model"])
    }

    @Test func codexCountsRepeatedUpdatesOnceAndDoesNotImportResumedHistory() throws {
        var translator = CodexTranslator(workingDirectory: "/tmp")
        translator.rootThreadID = "root"
        _ = translator.translate(method: "turn/started", params: ["threadId": "root"])
        func update(_ total: Int, _ last: Int, thread: String = "root") -> JSONValue {
            ["threadId": .string(thread), "tokenUsage": ["total": ["inputTokens": .int(Int64(total)), "outputTokens": 10],
                "last": ["inputTokens": .int(Int64(last)), "outputTokens": 2]]]
        }
        _ = translator.translate(method: "thread/tokenUsage/updated", params: update(1100, 100))
        _ = translator.translate(method: "thread/tokenUsage/updated", params: update(1100, 100))
        _ = translator.translate(method: "thread/tokenUsage/updated", params: update(9999, 9999, thread: "child"))
        _ = translator.translate(method: "thread/tokenUsage/updated", params: update(1150, 50))
        let events = translator.translate(method: "turn/completed", params: ["threadId": "root", "turn": ["status": "completed"]])
        guard case .turnFinished(let summary) = try #require(events.last) else { Issue.record("Missing result"); return }
        #expect(summary.inputTokens == 150 && summary.outputTokens == 2)
        #expect(summary.usage?.models.first?.costUSD == nil)
        _ = translator.translate(method: "turn/started", params: ["threadId": "root"])
        _ = translator.translate(method: "thread/tokenUsage/updated", params: update(1200, 50))
        guard case .turnFinished(let next) = translator.translate(method: "turn/completed", params: ["threadId": "root", "turn": ["status": "completed"]]).last else {
            Issue.record("Missing second result"); return
        }
        #expect(next.inputTokens == 50)
    }

    @Test @MainActor func claudeRecordingRetainsPerModelTokensAndCacheBreakdown() throws {
        let session = try replay("claude-plan.jsonl")
        let summary = try #require(session.turnEnds.first)
        let models = try #require(summary.usage?.models)
        #expect(models.count == 2)
        #expect(models.reduce(0) { $0 + ($1.inputTokens ?? 0) } == summary.inputTokens)
        #expect(models.reduce(0) { $0 + ($1.outputTokens ?? 0) } == summary.outputTokens)
        #expect(summary.usage?.cumulative == true)
    }
}
