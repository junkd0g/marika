import Foundation
import Testing
@testable import MarikaCore

struct ProjectWorkflowTests {
    private func git(_ args: [String], root: URL) async throws -> String {
        let result = try await Command.run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", root.path] + args)
        #expect(result.succeeded, Comment(rawValue: result.errorOutput))
        return result.output
    }
    @Test func partialStagingUnstagingAndRevertPreserveOtherEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await git(["init", "-b", "main"], root: root)
        _ = try await git(["config", "user.name", "Test"], root: root)
        _ = try await git(["config", "user.email", "test@example.test"], root: root)
        let original = (1...35).map { "Line \($0)" }.joined(separator: "\n") + "\n"
        let file = root.appendingPathComponent("a file.txt")
        try original.write(to: file, atomically: true, encoding: .utf8)
        _ = try await git(["add", "."], root: root)
        _ = try await git(["commit", "-m", "base"], root: root)
        let changed = original.replacingOccurrences(of: "Line 2\n", with: "First edit\n").replacingOccurrences(of: "Line 30\n", with: "Second edit\n")
        try changed.write(to: file, atomically: true, encoding: .utf8)
        let repository = RepositoryActions(root: root, environment: ProcessInfo.processInfo.environment)
        var patch = try await repository.patch(try #require(await repository.changes().first))
        #expect(patch.hunks.count == 2)
        try await repository.edit(.stage, patch: patch, hunk: 0)
        let indexed = try await git(["show", ":a file.txt"], root: root)
        #expect(indexed.contains("First edit") && !indexed.contains("Second edit"))
        patch = try await repository.patch(try #require(await repository.changes().first(where: \.staged)))
        try await repository.edit(.unstage, patch: patch, hunk: 0)
        #expect(try await git(["diff", "--cached"], root: root).isEmpty)
        patch = try await repository.patch(try #require(await repository.changes().first))
        try await repository.edit(.revert, patch: patch, hunk: 0)
        let remaining = try String(contentsOf: file, encoding: .utf8)
        #expect(remaining.contains("Line 2\n") && remaining.contains("Second edit"))
        await #expect(throws: AgentError.self) { try await repository.edit(.stage, patch: patch) }
        patch = try await repository.patch(try #require(await repository.changes().first))
        try await repository.edit(.stage, patch: patch)
        _ = try await repository.commit("Keep second edit")
        #expect(try await repository.changes().isEmpty)
        let remote = root.appendingPathComponent("remote.git")
        _ = try await git(["init", "--bare", remote.path], root: root)
        _ = try await git(["remote", "add", "origin", remote.path], root: root)
        _ = try await repository.push()
        #expect(try await git(["log", "main", "-1", "--format=%s"], root: remote).contains("Keep second edit"))
    }
    @Test func newBinaryFilesCanBeStagedFromNestedProjects() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let subdirectory = root.appendingPathComponent("service")
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await git(["init", "-b", "main"], root: root)
        try Data([0, 255, 1]).write(to: subdirectory.appendingPathComponent("image.bin"))
        let repository = RepositoryActions(root: subdirectory, environment: ProcessInfo.processInfo.environment)
        let change = try #require(await repository.changes().first)
        let patch = try await repository.patch(change)
        #expect(patch.display.isBinary)
        try await repository.edit(.stage, patch: patch)
        #expect(try await git(["diff", "--cached", "--name-only"], root: root).contains("service/image.bin"))
    }

    @Test func codeReviewSnapshotsKeepWorkingAndBranchChangesSeparate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await git(["init", "-b", "main"], root: root)
        let tracked = root.appendingPathComponent("tracked.txt")
        try "original\n".write(to: tracked, atomically: true, encoding: .utf8)
        _ = try await git(["add", "."], root: root)
        _ = try await git(["-c", "user.name=Test", "-c", "user.email=test@example.test", "commit", "-m", "base"], root: root)
        _ = try await git(["checkout", "-b", "feature"], root: root)
        try "branch change\n".write(to: tracked, atomically: true, encoding: .utf8)
        _ = try await git(["-c", "user.name=Test", "-c", "user.email=test@example.test", "commit", "-am", "feature"], root: root)
        try "staged change\n".write(to: tracked, atomically: true, encoding: .utf8)
        _ = try await git(["add", "tracked.txt"], root: root)
        try "staged change\nunstaged change\n".write(to: tracked, atomically: true, encoding: .utf8)
        let newFile = root.appendingPathComponent("-new file.txt")
        try "new content\n".write(to: newFile, atomically: true, encoding: .utf8)
        let repository = RepositoryActions(root: root, environment: ProcessInfo.processInfo.environment)
        let before = try await git(["status", "--porcelain=v1"], root: root)
        let patch = try await repository.codeReviewWorkingPatch()
        #expect(patch.contains("+staged change\n+unstaged change\n"))
        #expect(patch.contains("+new content\n"))
        #expect(try CodeReviewSnapshot(patch: patch).files == 2)
        #expect(try await git(["status", "--porcelain=v1"], root: root) == before)
        let comparison = try await repository.codeReviewBranchPatch(base: "main", head: "feature")
        #expect(comparison.contains("+branch change\n"))
        #expect(!comparison.contains("unstaged change") && !comparison.contains("new content"))
    }

    @Test func codeReviewPagingAndRecoveryPreserveReviewerAssignments() throws {
        let patch = "diff --git a/file b/file\n+" + String(repeating: "⚙️", count: 6_000) + "\n"
        let snapshot = try CodeReviewSnapshot(patch: patch)
        #expect(snapshot.pages.count > 1)
        #expect(snapshot.pages.allSatisfy { $0.utf8.count <= 16_000 })
        #expect(snapshot.pages.joined().utf8.elementsEqual(patch.utf8))
        let rule = try CodeReviewRule(name: "Regression tests", instructions: "Check coverage for changed behavior.")
        let reviewers = (1...6).map { CodeReviewReviewer(provider: .codex, model: "fixture-model", focus: "Focus \($0)") }
        var run = try CodeReviewRun(source: .workingChanges, target: "Work", repositoryPath: "/fixture", snapshot: snapshot,
                                    instructions: "Review this patch.", rules: [rule], reviewers: reviewers)
        #expect(Set(run.assignments.map(\.id)).count == 6)
        #expect(run.prompt(for: run.assignments[0]).contains("Focus 1"))
        #expect(!run.prompt(for: run.assignments[0]).contains("Focus 2"))
        run.assignments[0].status = .starting
        run.assignments[1].status = .starting
        let restoredID = run.assignments[0].id
        run = try JSONDecoder().decode(CodeReviewRun.self, from: JSONEncoder().encode(run))
        run.recover(sessionIDs: [restoredID])
        #expect(run.assignments.map(\.status) == [.started, .failed, .queued, .queued, .queued, .queued])
    }

    @Test func codeReviewDraftValidatesTargetAndPreservesRuleScope() throws {
        let sessionID = UUID()
        let ruleID = UUID()
        let draft = try CodeReviewDraft(json: [
            "title": "Review retry behavior", "source": "Branch comparison", "base": "main", "compare": "retry",
            "reviewers": [["provider": "codex", "model": "fixture-model", "focus": "Correctness"]],
            "projectRuleIDs": [.string(ruleID.uuidString)],
            "rules": [["name": "Retry tests", "instructions": "Check exhausted retries.", "saveToProject": true]]
        ], sessionID: sessionID, repositoryPath: "/local/repo")
        let decoded = try JSONDecoder().decode(CodeReviewDraft.self, from: JSONEncoder().encode(draft))
        #expect(decoded == draft)
        #expect(draft.sessionID == sessionID && draft.projectRuleIDs == [ruleID])
        #expect(draft.rules.first?.rule.name == "Retry tests" && draft.rules.first?.saveToProject == true)
        #expect(draft.reviewers.first?.model == "fixture-model")
        #expect(throws: AgentError.self) {
            try CodeReviewDraft(json: ["title": "Conflicting target", "source": "Working changes", "pullRequestNumber": 7],
                                sessionID: sessionID, repositoryPath: "/local/repo")
        }
    }

    @Test func codeReviewFindingsUseFrozenEvidenceAndMergeAcrossReviewers() throws {
        let path = "café.swift"
        let patch = #"""
            diff --git "a/caf\303\251.swift" "b/caf\303\251.swift"
            --- "a/caf\303\251.swift"
            +++ "b/caf\303\251.swift"
            @@ -5 +9 @@
            -return previous()
            +return fallback()
            """#
        let snapshot = try CodeReviewSnapshot(patch: patch)
        func report(_ title: String, severity: String, line: Int = 9, side: String = "after", evidence: String = "fallback()") throws -> CodeReviewReport {
            try CodeReviewReport(json: [
                "summary": "Checked fallback paths.", "findings": [[
                    "title": .string(title), "severity": .string(severity), "path": .string(path),
                    "line": .int(Int64(line)), "side": .string(side), "evidence": .string(evidence),
                    "impact": "The caller cannot detect the failure.", "action": "Return an error."
                ]]
            ], snapshot: snapshot)
        }
        let first = try report("Fallback hides errors", severity: "medium")
        let second = try report("Fallback hides errors.", severity: "high")
        let before = try report("Lost behavior", severity: "low", line: 5, side: "before", evidence: "previous()")
        #expect(first.findings.first?.evidence == "return fallback()")
        let finding = try #require(before.findings.first)
        let excerpt = try #require(finding.evidence(in: snapshot))
        #expect(excerpt.lines[excerpt.highlightedIndex].oldNumber == 5)
        #expect(throws: AgentError.self) { try report("Wrong side", severity: "low", line: 5, evidence: "previous()") }
        #expect(throws: AgentError.self) { try report("Wrong evidence", severity: "low", evidence: "not in the diff") }

        var run = try CodeReviewRun(source: .workingChanges, target: "Work", repositoryPath: "/fixture", snapshot: snapshot,
                                    instructions: "", rules: [], reviewers: [.init(provider: .codex), .init(provider: .claude)])
        run.assignments[0].report = first
        run.assignments[1].report = second
        let group = try #require(run.findings.first)
        #expect(run.findings.count == 1 && group.reports.count == 2 && group.primary.severity == .high)
        run.dismissedFindings = [group.id]
        let restored = try JSONDecoder().decode(CodeReviewRun.self, from: JSONEncoder().encode(run))
        #expect(restored.dismissedFindings?.contains(group.id) == true)
        #expect(restored.findings.first?.id == group.id)
    }
    @Test func playbooksAndConnectionsRoundTripAndResolveEnvironment() throws {
        var tools = ProjectTools()
        tools.skills = [ProjectSkill(name: "Review", instructions: "Inspect error paths.")]
        tools.mcpConfig = #"{"mcpServers":{"test":{"command":"echo","args":["hello"],"env":{"TOKEN":"${TEST_TOKEN}"}}}}"#
        let decoded = try JSONDecoder().decode(ProjectTools.self, from: JSONEncoder().encode(tools))
        #expect(decoded.instructions.contains("Inspect error paths."))
        let servers = try ProjectMCP.servers(decoded.mcpConfig)
        #expect(throws: AgentError.self) { try ProjectMCP.resolved(servers, environment: [:]) }
        let resolved = try ProjectMCP.resolved(servers, environment: ["TEST_TOKEN": "test-only"])
        #expect(resolved["test"]?["env"]?["TOKEN"]?.string == "test-only")
        #expect(try ProjectMCP.codexArguments(resolved).contains(where: { $0.contains("mcp_servers.test.env=") }))
    }
    @Test func setupRunsInsideItsWorktreeAndReportsFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await ProjectSetup.run(command: "printf ready > setup.txt", directory: root, environment: ProcessInfo.processInfo.environment)
        #expect(try String(contentsOf: root.appendingPathComponent("setup.txt"), encoding: .utf8) == "ready")
        await #expect(throws: AgentError.self) { try await ProjectSetup.run(command: "exit 7", directory: root, environment: ProcessInfo.processInfo.environment) }
    }
}
