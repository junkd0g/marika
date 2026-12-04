import Foundation
import Testing
@testable import MarikaCore

struct ReleaseCenterTests {
    @Test func publishChecksTheDraftAndBothAssetDigests() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("marika-release-center-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = folder.appendingPathComponent("repo")
        let archiveFiles = folder.appendingPathComponent("Marika.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archiveFiles, withIntermediateDirectories: true)
        func run(_ tool: String, _ args: [String], directory: URL) async throws -> CommandResult {
            let result = try await Command.run(URL(fileURLWithPath: tool), args, workingDirectory: directory)
            guard result.succeeded else { throw AgentError.launchFailed(result.errorOutput) }
            return result
        }
        _ = try await run("/usr/bin/git", ["init", "-q"], directory: repo)
        _ = try await run("/usr/bin/git", ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                          "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-qm", "Fixture"], directory: repo)
        _ = try await run("/usr/bin/git", ["remote", "add", "origin", "https://github.com/fixture/marika.git"], directory: repo)
        let commit = try await run("/usr/bin/git", ["rev-parse", "HEAD"], directory: repo).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "app.marika.desktop", "CFBundleShortVersionString": "0.3.0",
            "MarikaSourceRevision": commit, "MarikaSourceModified": false
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: archiveFiles.appendingPathComponent("Info.plist"))
        _ = try await run("/usr/bin/zip", ["-qr", "Marika.app.zip", "Marika.app"], directory: folder)
        let cli = folder.appendingPathComponent("gh")
        let fixture = #"""
        #!/usr/bin/python3
        import hashlib, json, os, pathlib, shutil, sys
        argv = sys.argv[1:]
        root = pathlib.Path(os.environ["MARIKA_TEST_FIXTURE"])
        commit = os.environ["MARIKA_TEST_COMMIT"]
        draft = root / "draft.json"
        action = argv[:2]
        if action == ["run", "list"]:
            print(json.dumps([{"databaseId":1,"headSha":commit,"status":"completed","conclusion":"success","url":"https://github.com/fixture/marika/actions/runs/1"}]))
        elif action == ["run", "view"]:
            print(json.dumps({"jobs": [{"name":name,"status":"completed","conclusion":"success"} for name in ["Release readiness","Signed package checks"]]}))
        elif action == ["run", "download"]:
            shutil.copyfile(root / "Marika.app.zip", pathlib.Path(argv[argv.index("--dir")+1]) / "Marika.app.zip")
        elif action == ["api", "--hostname"]:
            tag = root / "tag"
            print(json.dumps([{"ref": tag.read_text()}] if tag.exists() else []))
        elif action == ["release", "create"]:
            files = [pathlib.Path(name) for name in argv[3:5]]
            assets = [{"name": p.name, "digest": "sha256:" + hashlib.sha256(p.read_bytes()).hexdigest()} for p in files]
            draft.write_text(json.dumps({
                "targetCommitish":argv[argv.index("--target")+1], "isDraft":True, "isPrerelease":True, "assets":assets,
                "body":pathlib.Path(argv[argv.index("--notes-file")+1]).read_text()}))
        elif action == ["release", "view"]:
            print(draft.read_text())
        elif action == ["release", "edit"]:
            (root / "published").write_text(argv[2])
        else:
            raise SystemExit("Unexpected fixture command")
        """#
        try fixture.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let service = ReleaseCenter(root: repo, environment: [
            "PATH": folder.path + ":/usr/bin:/bin", "MARIKA_TEST_COMMIT": commit, "MARIKA_TEST_FIXTURE": folder.path
        ])
        let candidate = try await service.inspect(workflow: "macOS checks")
        #expect(candidate.ready && candidate.commit == commit)
        let prepared = try await service.prepare(candidate, workflow: "macOS checks", tag: "v0.3.0-preview.1", notes: "Reviewed notes")
        let release = try JSONDecoder().decode(PreparedRelease.self, from: JSONEncoder().encode(prepared))
        #expect(release.matchesNotes("Reviewed notes"))
        let draftFile = folder.appendingPathComponent("draft.json")
        let original = try String(contentsOf: draftFile, encoding: .utf8)
        let edited = original.replacingOccurrences(of: "Reviewed notes", with: "Edited after review")
        try edited.write(to: draftFile, atomically: true, encoding: .utf8)
        await #expect(throws: AgentError.self) { _ = try await service.publish(release, workflow: "macOS checks") }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("published").path))
        try original.write(to: draftFile, atomically: true, encoding: .utf8)
        let tagFile = folder.appendingPathComponent("tag")
        try "refs/tags/v0.3.0-preview.1".write(to: tagFile, atomically: true, encoding: .utf8)
        await #expect(throws: AgentError.self) { _ = try await service.publish(release, workflow: "macOS checks") }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("published").path))
        try FileManager.default.removeItem(at: tagFile)
        let url = try await service.publish(release, workflow: "macOS checks")
        #expect(url.lastPathComponent == "v0.3.0-preview.1")
        #expect(try String(contentsOf: folder.appendingPathComponent("published"), encoding: .utf8) == "v0.3.0-preview.1")
    }

    @Test func requiresBothGatesAndAnExactCleanCandidate() throws {
        let passing = try JSONDecoder().decode([ReleaseCandidate.Check].self, from: Data("""
            [{"name":"Signed package checks","status":"completed","conclusion":"success"},
             {"name":"Release readiness","status":"completed","conclusion":"success"}]
            """.utf8))
        let pending = try JSONDecoder().decode(ReleaseCandidate.Check.self, from: Data("""
            {"name":"Release readiness","status":"in_progress"}
            """.utf8))
        func candidate(clean: Bool = true, runID: Int? = 1, checks: [ReleaseCandidate.Check]) -> ReleaseCandidate {
            ReleaseCandidate(repository: "fixture/project", commit: String(repeating: "a", count: 40),
                             clean: clean, checks: checks, runID: runID, runURL: nil)
        }
        #expect(candidate(checks: passing).ready)
        #expect(!candidate(clean: false, checks: passing).ready)
        #expect(!candidate(runID: nil, checks: passing).ready)
        #expect(!candidate(checks: [passing[0], pending]).ready)
        #expect(!candidate(checks: [passing[1]]).ready)
    }
}
