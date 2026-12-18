import Foundation
import Testing
@testable import MarikaCore

struct GitHostingTests {
    @Test func remoteDetectionPreservesNestedGitLabPathsAndRejectsCredentialURLs() throws {
        #expect(try HostingRepository(remote: "git@github.com:org/repo.git").path == "org/repo")
        let gitlab = try HostingRepository(remote: "https://gitlab.com/group/subgroup/repo.git")
        #expect(gitlab.provider == .gitlab && gitlab.apiRoot == "projects/group%2Fsubgroup%2Frepo")
        #expect(try HostingRepository(remote: "ssh://git@git.example/team/repo", provider: .gitea).host == "git.example")
        #expect(throws: AgentError.self) { try HostingRepository(remote: "https://user:secret@github.com/org/repo") }
        #expect(throws: AgentError.self) { try HostingRepository(remote: "https://evil.example/org/repo", provider: .bitbucket) }
        #expect(throws: AgentError.self) { try HostingRepository(remote: "https://github.com/../repo") }
    }

    @Test func providerRequestsUseCorrectEndpointsAndStructuredPayloads() throws {
        let gitlab = try HostingRepository(remote: "git@gitlab.com:group/repo.git")
        let create = try HostingAPI.create(gitlab, kind: .pullRequest, title: "Fix", body: "literal `text`\nnext", source: "feature", target: "main", draft: true)
        #expect(create.method == "POST" && create.path == "projects/group%2Frepo/merge_requests")
        #expect(create.body?["title"]?.string == "Draft: Fix" && create.body?["description"]?.string == "literal `text`\nnext")
        let bitbucket = try HostingRepository(remote: "git@bitbucket.org:team/repo.git")
        #expect(try HostingAPI.list(bitbucket, kind: .pullRequest, page: 2).path.contains("pagelen=50&page=2"))
        #expect(throws: AgentError.self) { try HostingAPI.list(bitbucket, kind: .issue, page: 1) }
        let gitea = try HostingRepository(remote: "https://codeberg.org/team/repo.git")
        #expect(try HostingAPI.list(gitea, kind: .issue, page: 1).path.contains("type=issues"))
    }

    @Test func normalizesItemsAndDoesNotExposeCrossHostLinks() throws {
        let github = try HostingRepository(remote: "https://github.com/team/repo")
        let json = try JSONValue(parsing: Data(#"[{"number":4,"title":"Bug","body":"Details","html_url":"https://github.com/team/repo/issues/4","user":{"login":"dev"}},{"number":5,"title":"PR","pull_request":{}},{"number":6,"title":"Unsafe link","html_url":"https://attacker.test/"}]"#.utf8))
        let items = try HostingAPI.parse(json, repo: github, kind: .issue)
        #expect(items.count == 2 && items[0].number == 4 && items[0].author == "dev")
        #expect(items[1].url == nil)
        let gitlab = try HostingRepository(remote: "https://gitlab.com/team/repo")
        let merge = try HostingAPI.parse(.array([["iid": 12, "id": 990, "title": "Merge", "source_branch": "fix", "target_branch": "main"]]), repo: gitlab, kind: .pullRequest)
        #expect(merge[0].number == 12 && merge[0].sourceBranch == "fix")
    }

    @Test func serviceReadsAndCreatesThroughOneProviderTransport() async throws {
        let repo = try HostingRepository(remote: "https://bitbucket.org/team/repo")
        let service = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { target, request, _ in
            #expect(target.provider == .bitbucket)
            let item: JSONValue = ["id": 8, "title": "Fix", "description": "Details", "state": "OPEN", "source": ["branch": ["name": "fix"]], "destination": ["branch": ["name": "main"]]]
            if request.method == "POST" {
                #expect(request.body?["source"]?["branch"]?["name"]?.string == "fix")
                return try item.serialized()
            }
            return try JSONValue.object(["values": .array([item])]).serialized()
        }
        let items = try await service.items(repo, kind: .pullRequest, page: 1)
        #expect(items.count == 1 && items[0].number == 8)
        let created = try await service.create(repo, kind: .pullRequest, title: "Fix", body: "Details", source: "fix", target: "main")
        #expect(created.number == 8)
        #expect(try HostingAPI.diff(repo, item: created).path.hasSuffix("/pullrequests/8/diff"))
    }

    @Test func paginationUsesRawPageSizeBeforeFilteringPullRequestsOutOfIssues() async throws {
        let repo = try HostingRepository(remote: "https://github.com/team/repo")
        let service = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { _, _, _ in
            try JSONValue.array((1...50).map { ["number": .int(Int64($0)), "title": "Pull request", "pull_request": [:]] }).serialized()
        }
        let page = try await service.page(repo, kind: .issue, number: 1)
        #expect(page.items.isEmpty && page.hasMore)
    }

    @Test func codeReviewCapturesAllGitLabDiffPagesAndRejectsOmissions() async throws {
        let repo = try HostingRepository(remote: "https://gitlab.com/team/repo")
        let item = try #require(HostingAPI.parse([["iid": 12, "title": "Review"]], repo: repo, kind: .pullRequest).first)
        let service = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { _, request, diff in
            #expect(diff && request.method == "GET")
            let indices = request.path.hasSuffix("&page=1") ? 1...100 : 101...101
            let files: [JSONValue] = indices.map {
                let path = JSONValue.string("file-\($0).txt")
                return ["old_path": path, "new_path": path, "diff": "@@ -1 +1 @@\n-before\n+after"]
            }
            return try JSONValue.array(files).serialized()
        }
        let patch = try await service.codeReviewDiff(repo, item: item)
        #expect(try CodeReviewSnapshot(patch: patch).files == 101)
        let omitted = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { _, _, _ in
            try JSONValue.array([["old_path": "large.txt", "new_path": "large.txt", "diff": "", "too_large": true]]).serialized()
        }
        await #expect(throws: AgentError.self) { try await omitted.codeReviewDiff(repo, item: item) }
    }

    @Test func draftResolvesAnExactPullRequestNumberOnTheRepositoryHost() async throws {
        let repo = try HostingRepository(remote: "https://gitlab.com/team/repo")
        let service = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { target, request, diff in
            #expect(target == repo && request.method == "GET" && !diff)
            #expect(request.path.hasSuffix("/merge_requests/871"))
            return try JSONValue.object(["iid": 871, "id": 1500, "title": "Fix retries"]).serialized()
        }
        let requested = try await service.pullRequest(repo, number: 871)
        #expect(requested.number == 871 && requested.title == "Fix retries")
    }

    @Test func draftPublicationChecksThatHostedBranchesMatchThePreview() async throws {
        let repo = try HostingRepository(remote: "https://github.com/team/repo")
        let branch = PullRequestBranch(origin: "https://github.com/team/repo", source: "fix/ticket", target: "main",
                                       head: "head-commit", base: "base-commit", targets: ["main"], files: ["Readme.md"])
        let service = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { _, request, _ in
            #expect(request.method == "GET" && request.body == nil)
            switch request.path {
            case "repos/team/repo/branches/fix%2Fticket": return try JSONValue.object(["commit": ["sha": "head-commit"]]).serialized()
            case "repos/team/repo/branches/main": return try JSONValue.object(["commit": ["sha": "base-commit"]]).serialized()
            default: throw AgentError.protocolError("Unexpected verification request")
            }
        }
        try await service.verifyBranches(branch, in: repo)
        let stale = GitHostingService(root: URL(fileURLWithPath: "/tmp"), environment: [:]) { _, request, _ in
            #expect(request.path.hasSuffix("fix%2Fticket"))
            return try JSONValue.object(["commit": ["sha": "different-commit"]]).serialized()
        }
        await #expect(throws: AgentError.self) { try await stale.verifyBranches(branch, in: repo) }
    }
}
