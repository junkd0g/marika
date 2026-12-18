import Foundation

public actor GitHostingService {
    public typealias Transport = @Sendable (HostingRepository, HostingRequest, Bool) async throws -> Data
    private let transport: Transport
    public init(root: URL, environment: [String: String], transport: Transport? = nil) {
        self.transport = transport ?? { repo, request, diff in
            if repo.provider == .github || repo.provider == .gitlab {
                let name = repo.provider == .github ? "gh" : "glab"
                guard let executable = ShellEnvironment.locate(name, in: environment) else { throw AgentError.launchFailed("Install \(name) and run \(name) auth login for \(repo.host).") }
                var args = ["api", "--hostname", repo.host, "--method", request.method, request.path]
                if diff && repo.provider == .github { args += ["-H", "Accept: application/vnd.github.diff"] }
                var temporary: URL?
                defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
                if let body = request.body {
                    let path = FileManager.default.temporaryDirectory.appendingPathComponent("marika-hosting-\(UUID()).json")
                    try body.serialized().write(to: path, options: .atomic); temporary = path
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
                    args += ["--input", path.path]
                }
                let result = try await Command.run(executable, args, workingDirectory: root, environment: environment, timeout: 60, outputLimit: 4_000_000)
                guard result.succeeded else { throw AgentError.launchFailed(String(result.errorOutput.suffix(4000))) }
                return result.stdout
            }
            guard let token = Keychain.read(account: repo.credentialKey), !token.isEmpty else { throw AgentError.launchFailed("Save a token for \(repo.host) in Git Hosting account settings.") }
            guard !token.contains(where: \.isWhitespace) else { throw AgentError.launchFailed("The saved token contains whitespace. Save a valid API token in Account settings.") }
            var components = URLComponents(url: repo.baseURL, resolvingAgainstBaseURL: false)!
            components.percentEncodedPath += String(request.path.prefix(while: { $0 != "?" }))
            components.percentEncodedQuery = request.path.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init)
            var outgoing = URLRequest(url: components.url!); outgoing.httpMethod = request.method
            outgoing.setValue((repo.provider == .bitbucket ? "Bearer " : "token ") + token, forHTTPHeaderField: "Authorization")
            outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
            outgoing.httpBody = try request.body?.serialized(); outgoing.timeoutInterval = 60
            let config = URLSessionConfiguration.ephemeral
            let session = URLSession(configuration: config, delegate: HostingNoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (data, response) = try await session.data(for: outgoing)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw AgentError.launchFailed("\(repo.provider.rawValue) returned HTTP \(code). Check the account token and repository permissions.")
            }
            guard data.count <= 4_000_000 else { throw AgentError.launchFailed("The hosting response is too large.") }
            return data
        }
    }
    public func items(_ repo: HostingRepository, kind: HostingItemKind, page: Int) async throws -> [HostingItem] {
        try await self.page(repo, kind: kind, number: page).items
    }
    public func page(_ repo: HostingRepository, kind: HostingItemKind, number: Int) async throws -> HostingPage {
        let request = try HostingAPI.list(repo, kind: kind, page: number)
        let json = try JSONValue(parsing: await transport(repo, request, false))
        let items = try HostingAPI.parse(json, repo: repo, kind: kind)
        return HostingPage(items: items, hasMore: repo.provider == .bitbucket ? json["next"]?.string != nil : (json.array?.count ?? 0) >= 50)
    }
    public func pullRequest(_ repo: HostingRepository, number: Int) async throws -> HostingItem {
        let request = try HostingAPI.pullRequest(repo, number: number)
        let response = try JSONValue(parsing: await transport(repo, request, false))
        guard let item = try HostingAPI.parse([response], repo: repo, kind: .pullRequest).first, item.number == number else {
            throw AgentError.launchFailed("The host did not return pull request #\(number).")
        }
        return item
    }
    public func create(_ repo: HostingRepository, kind: HostingItemKind, title: String, body: String, source: String = "", target: String = "", draft: Bool = true) async throws -> HostingItem {
        let request = try HostingAPI.create(repo, kind: kind, title: title, body: body, source: source, target: target, draft: draft)
        let json = try JSONValue(parsing: await transport(repo, request, false))
        guard let item = try HostingAPI.parse(.array([json]), repo: repo, kind: kind).first else { throw AgentError.launchFailed("The item may have been created, but the service did not return its ID. Refresh before trying again.") }
        return item
    }

    public func verifyBranches(_ branch: PullRequestBranch, in repo: HostingRepository) async throws {
        let source = try await commit(repo, branch: branch.source)
        guard source == branch.head else { throw AgentError.launchFailed("The branch on \(repo.host) differs from the preview. Push the reviewed commit and try again.") }
        let target = try await commit(repo, branch: branch.target)
        guard target == branch.base else { throw AgentError.launchFailed("The target branch moved on \(repo.host). Fetch origin and prepare the draft again.") }
    }

    private func commit(_ repo: HostingRepository, branch: String) async throws -> String {
        let request = try HostingAPI.branch(repo, name: branch)
        let json = try JSONValue(parsing: await transport(repo, request, false))
        let hash: String? = switch repo.provider {
        case .github: json["commit"]?["sha"]?.string
        case .gitlab, .gitea: json["commit"]?["id"]?.string
        case .bitbucket: json["target"]?["hash"]?.string
        }
        guard let hash else { throw AgentError.launchFailed("\(repo.host) did not return the commit for \(branch).") }
        return hash
    }
    public func comment(_ repo: HostingRepository, item: HostingItem, text: String) async throws {
        _ = try await transport(repo, HostingAPI.comment(repo, item: item, text: text), false)
    }
    public func diff(_ repo: HostingRepository, item: HostingItem) async throws -> String {
        let data = try await transport(repo, HostingAPI.diff(repo, item: item), true)
        if repo.provider == .gitlab {
            let json = try JSONValue(parsing: data)
            return (json.array ?? []).map { "--- \($0["old_path"]?.string ?? "")\n+++ \($0["new_path"]?.string ?? "")\n\($0["diff"]?.string ?? "")" }.joined(separator: "\n")
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func codeReviewDiff(_ repo: HostingRepository, item: HostingItem) async throws -> String {
        let request = try HostingAPI.diff(repo, item: item)
        guard repo.provider == .gitlab else {
            let data = try await transport(repo, request, true)
            guard data.count < CodeReviewSnapshot.maximumBytes else {
                throw AgentError.launchFailed("The pull request diff reached the 4 MB limit.")
            }
            return String(decoding: data, as: UTF8.self)
        }

        var patch = ""
        for page in 1...100 {
            let data = try await transport(repo, HostingRequest(path: request.path + "&page=\(page)"), true)
            guard let files = try JSONValue(parsing: data).array else {
                throw AgentError.launchFailed("GitLab did not return a diff for this merge request.")
            }
            for file in files {
                guard file["collapsed"]?.bool != true, file["too_large"]?.bool != true,
                      let old = file["old_path"]?.string, let new = file["new_path"]?.string,
                      let hunks = file["diff"]?.string else {
                    throw AgentError.launchFailed("GitLab omitted part of the diff. Review the branches locally.")
                }
                patch += "diff --git a/\(old) b/\(new)\n--- a/\(old)\n+++ b/\(new)\n\(hunks)\n"
                guard patch.utf8.count <= CodeReviewSnapshot.maximumBytes else {
                    throw AgentError.launchFailed("The merge request diff exceeds 4 MB.")
                }
            }
            if files.count < 100 { return patch }
        }
        throw AgentError.launchFailed("This merge request has too many files to capture. Review a smaller set of changes.")
    }
}

private final class HostingNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url
        completionHandler(request.url?.scheme == "https" && request.url?.host == original?.host && request.url?.port == original?.port ? request : nil)
    }
}
