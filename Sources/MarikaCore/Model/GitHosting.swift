import Foundation

public enum GitHostingProvider: String, Codable, CaseIterable, Sendable {
    case github = "GitHub", gitlab = "GitLab", bitbucket = "Bitbucket Cloud", gitea = "Gitea"
    public var supportsIssues: Bool { self != .bitbucket }
    public var supportsTicketDraftPublication: Bool { self != .gitea }
}
public struct HostingRepository: Codable, Hashable, Sendable {
    public var provider: GitHostingProvider
    public var host: String
    public var path: String
    public var credentialKey: String { "git-hosting-\(provider.rawValue)-\(host)" }
    public init(remote: String, provider override: GitHostingProvider? = nil) throws {
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL?
        if remote.contains("://") { url = URL(string: remote) }
        else if let colon = remote.firstIndex(of: ":") { url = URL(string: "ssh://" + remote[..<colon] + "/" + remote[remote.index(after: colon)...]) }
        else { url = nil }
        guard let url, ["ssh", "https"].contains(url.scheme), let host = url.host?.lowercased(), !host.isEmpty,
              url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil || url.port == (url.scheme == "ssh" ? 22 : 443) else { throw AgentError.launchFailed("Use an SSH or HTTPS repository remote without credentials or a custom port.") }
        guard url.scheme == "ssh" || url.user == nil else { throw AgentError.launchFailed("Remove credentials from the repository URL.") }
        self.host = host
        if let override { provider = override }
        else if host == "github.com" { provider = .github }
        else if host == "gitlab.com" { provider = .gitlab }
        else if host == "bitbucket.org" { provider = .bitbucket }
        else if host == "codeberg.org" { provider = .gitea }
        else { throw AgentError.launchFailed("Choose the provider for this self-hosted repository.") }
        var path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path = String(path.dropLast(4)) }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 2, (provider == .gitlab || components.count == 2),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil }),
              provider != .bitbucket || host == "bitbucket.org" else { throw AgentError.launchFailed("This repository path or provider host is unsupported.") }
        self.path = path
    }
    public var apiRoot: String {
        switch provider {
        case .github: "repos/" + path
        case .gitlab: "projects/" + (path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? path)
        case .bitbucket: "repositories/" + path
        case .gitea: "repos/" + path
        }
    }
    public var baseURL: URL {
        URL(string: provider == .bitbucket ? "https://api.bitbucket.org/2.0/" : "https://\(host)/api/v1/")!
    }
}

public enum HostingItemKind: String, Codable, CaseIterable, Sendable { case pullRequest = "Pull requests", issue = "Issues" }
public struct HostingItem: Codable, Hashable, Identifiable, Sendable {
    public var number: Int
    public var kind: HostingItemKind
    public var title: String
    public var body: String
    public var state: String
    public var author: String
    public var url: URL?
    public var sourceBranch: String?
    public var targetBranch: String?
    public var id: String { kind.rawValue + ":" + String(number) }
}
public struct HostingRequest: Sendable {
    public var method: String = "GET"
    public var path: String
    public var body: JSONValue?
    public init(method: String = "GET", path: String, body: JSONValue? = nil) { self.method = method; self.path = path; self.body = body }
}
public struct HostingPage: Sendable {
    public var items: [HostingItem]
    public var hasMore: Bool
}

public struct PullRequestBranch: Equatable, Sendable {
    public let origin: String
    public let source: String
    public let target: String
    public let head: String
    public let base: String
    public let targets: [String]
    public let files: [String]
}

public enum HostingAPI {
    static func branch(_ repo: HostingRepository, name: String) throws -> HostingRequest {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard name != ".", name != "..", !name.isEmpty,
              let encoded = name.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw AgentError.launchFailed("Choose a valid branch name.")
        }
        let path: String = switch repo.provider {
        case .github, .gitea: "/branches/"
        case .gitlab: "/repository/branches/"
        case .bitbucket: "/refs/branches/"
        }
        return HostingRequest(path: repo.apiRoot + path + encoded)
    }

    public static func list(_ repo: HostingRepository, kind: HostingItemKind, page: Int) throws -> HostingRequest {
        guard (1...1000).contains(page), kind != .issue || repo.provider.supportsIssues else { throw AgentError.launchFailed("Bitbucket Cloud retired native issues. Use your issue tracker instead.") }
        let resource: String
        switch repo.provider { case .gitlab: resource = kind == .issue ? "issues" : "merge_requests"
        case .bitbucket: resource = "pullrequests"
        default: resource = kind == .issue ? "issues" : "pulls" }
        let query: String
        switch repo.provider {
        case .gitlab: query = "state=opened&per_page=50&page=\(page)"
        case .bitbucket: query = "state=OPEN&pagelen=50&page=\(page)"
        case .gitea: query = "state=open&limit=50&page=\(page)" + (kind == .issue ? "&type=issues" : "")
        case .github: query = "state=open&per_page=50&page=\(page)"
        }
        return HostingRequest(path: repo.apiRoot + "/" + resource + "?" + query)
    }
    public static func parse(_ json: JSONValue, repo: HostingRepository, kind: HostingItemKind) throws -> [HostingItem] {
        guard let rows = json.array ?? json["values"]?.array else { throw AgentError.launchFailed("The hosting service returned an unexpected response.") }
        return rows.compactMap { row in
            if repo.provider == .github && kind == .issue && row["pull_request"] != nil { return nil }
            guard let number = row["number"]?.int ?? row["iid"]?.int ?? row["id"]?.int, let title = row["title"]?.string else { return nil }
            let address = row["html_url"]?.string ?? row["web_url"]?.string ?? row["links"]?["html"]?["href"]?.string
            let url = address.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host?.lowercased() == repo.host ? $0 : nil }
            return HostingItem(number: number, kind: kind, title: title,
                body: row["body"]?.string ?? row["description"]?.string ?? row["content"]?["raw"]?.string ?? "",
                state: row["state"]?.string ?? "", author: row["user"]?["login"]?.string ?? row["author"]?["username"]?.string ?? row["author"]?["display_name"]?.string ?? "",
                url: url, sourceBranch: row["head"]?["ref"]?.string ?? row["source_branch"]?.string ?? row["source"]?["branch"]?["name"]?.string,
                targetBranch: row["base"]?["ref"]?.string ?? row["target_branch"]?.string ?? row["destination"]?["branch"]?["name"]?.string)
        }
    }
    public static func create(_ repo: HostingRepository, kind: HostingItemKind, title: String, body: String, source: String, target: String, draft: Bool) throws -> HostingRequest {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 250, body.count <= 64000 else { throw AgentError.launchFailed("Enter a title under 250 characters and a description under 64,000 characters.") }
        var request = try list(repo, kind: kind, page: 1)
        request.path = String(request.path.prefix(while: { $0 != "?" })); request.method = "POST"
        if kind == .issue {
            request.body = ["title": .string(title), repo.provider == .gitlab ? "description" : "body": .string(body)]
        } else {
            guard [source, target].allSatisfy({ !$0.isEmpty && $0.count <= 200 && !$0.hasPrefix("-") && !$0.contains("\0") && !$0.contains("\n") }) else {
                throw AgentError.launchFailed("Enter source and target branch names.")
            }
            switch repo.provider {
            case .github, .gitea:
                request.body = ["title": .string(title), "body": .string(body), "head": .string(source), "base": .string(target), "draft": .bool(draft)]
            case .gitlab:
                request.body = ["title": .string(draft && !title.hasPrefix("Draft:") ? "Draft: " + title : title), "description": .string(body), "source_branch": .string(source), "target_branch": .string(target)]
            case .bitbucket:
                request.body = ["title": .string(title), "description": .string(body), "source": ["branch": ["name": .string(source)]], "destination": ["branch": ["name": .string(target)]], "draft": .bool(draft)]
            }
        }
        return request
    }
    public static func comment(_ repo: HostingRepository, item: HostingItem, text: String) throws -> HostingRequest {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 64000 else { throw AgentError.launchFailed("Enter a comment under 64,000 characters.") }
        let root: String, body: JSONValue
        switch repo.provider {
        case .github, .gitea: root = "/issues/\(item.number)/comments"; body = ["body": .string(text)]
        case .gitlab: root = "/\(item.kind == .issue ? "issues" : "merge_requests")/\(item.number)/notes"; body = ["body": .string(text)]
        case .bitbucket: root = "/pullrequests/\(item.number)/comments"; body = ["content": ["raw": .string(text)]]
        }
        return HostingRequest(method: "POST", path: repo.apiRoot + root, body: body)
    }
    public static func diff(_ repo: HostingRepository, item: HostingItem) throws -> HostingRequest {
        guard item.kind == .pullRequest else { throw AgentError.launchFailed("Only pull requests have diffs.") }
        switch repo.provider {
        case .github: return HostingRequest(path: repo.apiRoot + "/pulls/\(item.number)")
        case .gitlab: return HostingRequest(path: repo.apiRoot + "/merge_requests/\(item.number)/diffs?per_page=100")
        case .bitbucket: return HostingRequest(path: repo.apiRoot + "/pullrequests/\(item.number)/diff")
        case .gitea: return HostingRequest(path: repo.apiRoot + "/pulls/\(item.number).diff")
        }
    }

    static func pullRequest(_ repo: HostingRepository, number: Int) throws -> HostingRequest {
        guard number > 0 else { throw AgentError.launchFailed("Enter a valid pull request number.") }
        var request = try list(repo, kind: .pullRequest, page: 1)
        request.path = String(request.path.prefix(while: { $0 != "?" })) + "/\(number)"
        return request
    }
}
