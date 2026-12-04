import CryptoKit
import Foundation

public struct ReleaseCandidate: Codable, Hashable, Sendable {
    public let repository: String
    public let commit: String
    public let clean: Bool
    public let checks: [Check]

    public struct Check: Codable, Hashable, Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let status: String
        public let conclusion: String?
    }

    public let runID: Int?
    public let runURL: URL?
    public var ready: Bool {
        clean && runID != nil && ["Signed package checks", "Release readiness"].allSatisfy { name in
            checks.contains { $0.name == name && $0.status == "completed" && $0.conclusion == "success" }
        }
    }
}

public struct PreparedRelease: Codable, Hashable, Sendable {
    public let candidate: ReleaseCandidate
    public let tag: String
    public let url: URL
    public let asset: String
    public let checksum: String
    public let workflow: String
    let checksumFileDigest: String
    let notesDigest: String

    public func matchesNotes(_ notes: String) -> Bool {
        notesDigest == ReleaseCenter.digest(Data(notes.trimmed.utf8))
    }
}

public struct ReleaseCenter: Sendable {
    private struct Run: Decodable {
        let databaseId: Int
        let headSha: String
        let status: String
        let conclusion: String?
        let url: URL
    }

    private struct RunDetail: Decodable {
        let jobs: [ReleaseCandidate.Check]
    }

    private struct Draft: Decodable {
        let isDraft: Bool
        let isPrerelease: Bool
        let targetCommitish: String
        let body: String
        let assets: [Asset]
        struct Asset: Decodable { let name: String; let digest: String? }
    }

    private struct TagReference: Decodable { let ref: String }

    let root: URL
    let environment: [String: String]

    public init(root: URL, environment: [String: String]) {
        self.root = root
        self.environment = environment
    }

    public func inspect(workflow: String) async throws -> ReleaseCandidate {
        let remote = try await git(["remote", "get-url", "origin"]).trimmed
        let repository = try HostingRepository(remote: remote)
        guard repository.provider == .github, repository.host == "github.com" else {
            throw AgentError.launchFailed("Release Center requires a GitHub origin.")
        }
        let commit = try await git(["rev-parse", "--verify", "HEAD"]).trimmed
        let clean = try await git(["status", "--porcelain"]).trimmed.isEmpty
        let records = try await gh(["run", "list", "--repo", repository.path, "--workflow", workflow,
                                    "--commit", commit, "--limit", "10", "--json", "databaseId,headSha,status,conclusion,url"])
        let runs = try JSONDecoder().decode([Run].self, from: records.stdout).filter { $0.headSha == commit }
        let passingRun = runs.first { $0.status == "completed" && $0.conclusion == "success" }
        let visibleRun = passingRun ?? runs.first
        var checks: [ReleaseCandidate.Check] = []
        if let visibleRun {
            let result = try await gh(["run", "view", String(visibleRun.databaseId), "--repo", repository.path, "--json", "jobs"])
            checks = try JSONDecoder().decode(RunDetail.self, from: result.stdout).jobs
        }
        return ReleaseCandidate(repository: repository.path, commit: commit, clean: clean, checks: checks,
                                runID: passingRun?.databaseId, runURL: visibleRun?.url)
    }

    public func prepare(_ candidate: ReleaseCandidate, workflow: String, tag: String, notes: String) async throws -> PreparedRelease {
        guard candidate.ready, let runID = candidate.runID, Self.validTag(tag),
              !notes.trimmed.isEmpty, notes.utf8.count <= 100_000 else {
            throw AgentError.launchFailed("Choose a version, reviewed notes, and a clean candidate with passing release checks.")
        }
        try await confirm(candidate, workflow: workflow)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("marika-release-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await gh(["run", "download", String(runID), "--repo", candidate.repository,
                          "--name", "verified-macos-app", "--dir", folder.path], timeout: 180)
        let artifact = folder.appendingPathComponent("Marika.app.zip")
        let metadata = try await checked(URL(fileURLWithPath: "/usr/bin/unzip"),
                                         ["-p", artifact.path, "Marika.app/Contents/Info.plist"])
        guard let plist = try PropertyListSerialization.propertyList(from: metadata.stdout, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == "app.marika.desktop",
              plist["MarikaSourceRevision"] as? String == candidate.commit,
              plist["MarikaSourceModified"] as? Bool == false,
              let version = ReleaseVersion(String(tag.dropFirst()))?.display,
              plist["CFBundleShortVersionString"] as? String == String(version.prefix { $0 != "-" }) else {
            throw AgentError.launchFailed("The verified app archive does not match the selected version and commit.")
        }
        let name = "Marika-" + String(tag.dropFirst()) + "-preview-apple-silicon.zip"
        let asset = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: artifact, to: asset)
        let checksum = try Self.sha256(asset)
        let checksumFile = folder.appendingPathComponent(name + ".sha256")
        let checksumData = Data((checksum + "  " + name + "\n").utf8)
        try checksumData.write(to: checksumFile, options: .atomic)
        let notesFile = folder.appendingPathComponent("release.md")
        try notes.write(to: notesFile, atomically: true, encoding: .utf8)
        try await confirm(candidate, workflow: workflow)
        try await requireUnusedTag(tag, repository: candidate.repository)
        let created = try await gh(["release", "create", tag, asset.path, checksumFile.path, "--repo", candidate.repository,
                          "--target", candidate.commit, "--notes-file", notesFile.path, "--draft", "--prerelease",
                          "--title", "Marika " + version + " Developer Preview"], timeout: 180)
        let releasesURL = URL(string: "https://github.com/" + candidate.repository + "/releases")!
        let url = URL(string: created.output.trimmed).flatMap {
            $0.absoluteString.hasPrefix(releasesURL.absoluteString + "/") ? $0 : nil
        } ?? releasesURL
        return PreparedRelease(candidate: candidate, tag: tag, url: url, asset: name, checksum: checksum,
                               workflow: workflow,
                               checksumFileDigest: Self.digest(checksumData), notesDigest: Self.digest(Data(notes.trimmed.utf8)))
    }

    public func publish(_ release: PreparedRelease, workflow: String) async throws -> URL {
        try await confirm(release.candidate, workflow: workflow)
        let repository = release.candidate.repository
        let result = try await gh(["release", "view", release.tag, "--repo", repository, "--json",
                                   "isDraft,isPrerelease,targetCommitish,assets,body"])
        let draft = try JSONDecoder().decode(Draft.self, from: result.stdout)
        guard draft.isDraft, draft.isPrerelease, draft.targetCommitish == release.candidate.commit,
              draft.assets.contains(where: { $0.name == release.asset && $0.digest == "sha256:" + release.checksum }),
              draft.assets.contains(where: { $0.name == release.asset + ".sha256" && $0.digest == "sha256:" + release.checksumFileDigest }),
              Self.digest(Data(draft.body.trimmed.utf8)) == release.notesDigest else {
            throw AgentError.launchFailed("The draft, notes, or uploaded files changed. Review them again before publishing.")
        }
        try await requireUnusedTag(release.tag, repository: repository)
        _ = try await gh(["release", "edit", release.tag, "--repo", repository, "--draft=false", "--prerelease", "--latest=false"])
        return URL(string: "https://github.com/" + repository + "/releases/tag/" + release.tag)!
    }

    private func confirm(_ candidate: ReleaseCandidate, workflow: String) async throws {
        let current = try await inspect(workflow: workflow)
        guard candidate.ready, current.ready, candidate.commit == current.commit, candidate.repository == current.repository,
              candidate.runID == current.runID else {
            throw AgentError.launchFailed("The candidate or its verification changed. Check the source again.")
        }
    }

    private func requireUnusedTag(_ tag: String, repository: String) async throws {
        guard Self.validTag(tag) else { throw AgentError.launchFailed("Choose a version tag.") }
        let result = try await gh(["api", "--hostname", "github.com", "repos/" + repository + "/git/matching-refs/tags/" + tag])
        let matches = try JSONDecoder().decode([TagReference].self, from: result.stdout)
        guard !matches.contains(where: { $0.ref == "refs/tags/" + tag }) else {
            throw AgentError.launchFailed("This version tag already exists on GitHub. Choose an unused tag.")
        }
    }

    private func git(_ arguments: [String]) async throws -> String {
        try await checked(URL(fileURLWithPath: "/usr/bin/git"), arguments).output
    }

    private func gh(_ arguments: [String], timeout: Double = 60) async throws -> CommandResult {
        guard let gh = ShellEnvironment.locate("gh", in: environment) else {
            throw AgentError.launchFailed("Install GitHub CLI and sign in to check release readiness.")
        }
        return try await checked(gh, arguments, timeout: timeout)
    }

    private func checked(_ tool: URL, _ arguments: [String], timeout: Double = 30) async throws -> CommandResult {
        let result = try await Command.run(tool, arguments, workingDirectory: root,
                                           environment: environment, timeout: timeout, outputLimit: 2_000_000)
        guard result.succeeded else {
            throw AgentError.launchFailed(String((result.errorOutput.isEmpty ? result.output : result.errorOutput).suffix(2000)))
        }
        return result
    }

    private static func validTag(_ tag: String) -> Bool {
        tag.utf8.count <= 72 && tag.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9]+(?:[.-][a-zA-Z0-9]+)*)?$"#,
                                         options: .regularExpression) != nil
    }

    private static func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    fileprivate static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
