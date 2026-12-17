import Foundation
import Testing

@testable import MarikaCore

@MainActor
@Suite
struct GeminiTests {
    struct FixtureCLI {
        let directory: URL
        let executable: URL
        let log: URL

        var environment: [String: String] { ["PATH": "/usr/bin:/bin", "ACP_FIXTURE_LOG": log.path] }

        func frames() throws -> [JSONValue] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
                .map { try JSONValue(parsing: Data($0.utf8)) }
        }

        @MainActor func makeSession(_ meta: SessionMeta) -> SessionController {
            SessionController(meta: meta) { meta in
                GeminiSession(launch: AgentLaunch(executable: executable, environment: environment,
                    workingDirectory: directory, conversationID: meta.conversationID, settings: meta.settings))
            }
        }
    }

    private func install() throws -> FixtureCLI {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gemini-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let executable = directory.appendingPathComponent("agy")
        try FileManager.default.copyItem(at: Fixture.url("fake-antigravity.py"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return FixtureCLI(directory: directory, executable: executable, log: directory.appendingPathComponent("frames.jsonl"))
    }

    private func wait(_ description: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), "Timed out waiting for \(description)")
    }

    @Test func discoversModelsAndDistinguishesSignOutFromConnectionErrors() async throws {
        let cli = try install()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let probe = await GeminiCLI.probe(executable: cli.executable, environment: cli.environment)
        #expect(probe.status.readiness == .ready)
        #expect(probe.status.version == "1.2.3")
        #expect(probe.rateLimit == nil)
        #expect(probe.capabilities?.models.map(\.id) == ["gemini-fixture-flash", "gemini-fixture-pro"])
        #expect(probe.capabilities?.models.first(where: \.isDefault)?.id == "gemini-fixture-flash")
        var environment = cli.environment
        environment["ACP_FIXTURE_SIGNED_OUT"] = "1"
        let signedOut = await GeminiCLI.probe(executable: cli.executable, environment: environment)
        #expect(signedOut.status.readiness == .signedOut)
        #expect(signedOut.capabilities == nil)
        let broken = await GeminiCLI.probe(executable: cli.directory.appendingPathComponent("missing"), environment: environment)
        if case .unavailable = broken.status.readiness {} else { Issue.record("Missing executable was reported as signed out") }
        #expect(try cli.frames().filter { $0["method"]?.string == "session/prompt" }.isEmpty)
    }

    @Test func readsSupportedAntigravityQuotaWithoutStartingATurn() async throws {
        let cli = try install()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        var environment = cli.environment
        environment["ACP_FIXTURE_VERSION"] = "1.5.22"
        let probe = await GeminiCLI.probe(executable: cli.executable, environment: environment)
        let limits = try #require(probe.rateLimit)
        #expect(limits.windows.map(\.remainingFraction) == [0.75, 0.5])
        #expect(limits.windows.map(\.label) == ["Gemini · 5-hour limit", "Claude & GPT · Weekly limit"])
        #expect(limits.windows.allSatisfy { $0.resetsAt != nil })
        let methods = try cli.frames().compactMap { $0["method"]?.string }
        #expect(methods.contains("usage"))
        #expect(!methods.contains("session/prompt"))
    }

    @Test func streamsAndResumesWithTheSelectedModelAndPermissionMode() async throws {
        let cli = try install()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let meta = SessionMeta(projectID: UUID(), agent: .gemini, model: "gemini-fixture-pro", mode: .plan)
        let original = cli.makeSession(meta)
        original.send(UserInput(text: "first message"))
        try await wait("the first turn") { !original.isBusy }
        #expect(original.meta.conversationID == "fixture-gemini-session")
        #expect(original.reportedModel == "gemini-fixture-pro")
        #expect(original.turnEnds.last?.outcome == .completed)
        #expect(original.turnEnds.last?.usage?.models.first?.inputTokens == 19)
        await original.shutdown()

        let reopened = cli.makeSession(original.meta)
        reopened.send(UserInput(text: "second message"))
        try await wait("a resumed turn") { !reopened.isBusy }
        #expect(reopened.turnEnds.last?.outcome == .completed)
        #expect(reopened.items.contains { $0.content == .assistant(text: "Gemini fixture reply") })
        await reopened.shutdown()
        let frames = try cli.frames()
        #expect(frames.filter { $0["method"]?.string == "session/new" }.count == 1)
        #expect(frames.filter { $0["method"]?.string == "session/resume" }.count == 1)
        let settings = frames.filter { $0["method"]?.string == "session/set_config_option" }
        #expect(settings.map { $0["params"]?["value"]?.string } == ["gemini-fixture-pro", "plan", "gemini-fixture-pro", "plan"])
    }

    @Test func asksBeforeExecutingAndClearsPendingApprovalOnStop() async throws {
        let cli = try install()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let session = cli.makeSession(SessionMeta(projectID: UUID(), agent: .gemini))
        session.send(UserInput(text: "first approval"))
        try await wait("the first approval") { session.pendingApproval != nil }
        let approval = try #require(session.pendingApproval)
        #expect(approval.detail == "printf fixture")
        #expect(approval.rememberOptions.isEmpty)
        session.answer(approval, with: .allow())
        try await wait("the approved turn") { !session.isBusy }
        #expect(session.turnEnds.last?.outcome == .completed)

        session.send(UserInput(text: "second approval"))
        try await wait("the second approval") { session.pendingApproval != nil }
        session.interrupt()
        try await wait("the cancelled turn") { !session.isBusy }
        #expect(session.pendingApproval == nil)
        #expect(session.turnEnds.last?.outcome == .interrupted)
        await session.shutdown()
        let replies = try cli.frames().filter { $0["id"]?.string == "permission" }
        #expect(replies.map { $0["result"]?["outcome"]?["outcome"]?.string } == ["selected", "cancelled"])
        #expect(replies.first?["result"]?["outcome"]?["optionId"]?.string == "allow-once")
    }
}
