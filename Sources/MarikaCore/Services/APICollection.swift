import Foundation

public enum APIRequestProtocol: String, CaseIterable, Identifiable, Sendable {
    case http = "HTTP", graphQL = "GraphQL", grpc = "gRPC"
    public var id: String { rawValue }

    public func makeRequest(name: String, baseURL: String, path: String) -> APIEndpoint {
        switch self {
        case .http:
            APIEndpoint(name: name, method: "GET", path: path, source: "", target: baseURL, manualID: UUID())
        case .graphQL:
            APIEndpoint(name: name, method: "GRAPHQL", path: path, source: "", body: "query { __typename }",
                        target: baseURL, variables: "{}", manualID: UUID())
        case .grpc:
            APIEndpoint(name: name, method: "GRPC", path: path, source: "", body: "{}",
                        target: baseURL, manualID: UUID())
        }
    }
}

public struct APIEndpoint: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var method: String
    public var path: String
    public var source: String
    public var line: Int?
    public var headers: [String: String]?
    public var body: String?
    public var target: String?
    public var variables: String?
    public var protoFile: String?
    public var importPaths: [String]?
    public var note: String?
    /// Values entered in the playground, retained separately from the route template.
    public var pathParameters: [String: String]?
    public var operationName: String?
    public var manualID: UUID?
    public var id: String {
        if let manualID { return "manual:" + manualID.uuidString }
        let route = method + " " + path.components(separatedBy: "?")[0]
        let operation = method == "GRAPHQL" ? route + " " + name : route
        return target.map { operation + " @ " + $0 } ?? operation
    }
}

public struct APICollection: Codable, Hashable, Sendable {
    public var baseURL: String
    public var endpoints: [APIEndpoint]
    public var composeFiles: [String]?
    public var profiles: [String]?
    public var startupNote: String?

    public static func projectFile(_ path: String, root: URL) throws -> URL {
        let directory = root.resolvingSymlinksInPath().standardizedFileURL
        let url = directory.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard !path.hasPrefix("/"), url.path.hasPrefix(directory.path + "/"),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw AgentError.launchFailed("File must exist inside the project: " + path)
        }
        return url
    }

    public func validate(at root: URL) throws {
        guard ["http","https","grpc","grpcs"].contains(URL(string: baseURL)?.scheme), URL(string: baseURL)?.host != nil else {
            throw AgentError.launchFailed("Provide a base URL with a scheme and host.")
        }
        for entry in endpoints {
            guard entry.manualID == nil else { throw AgentError.launchFailed("Publish source-backed endpoints only.") }
            _ = try Self.projectFile(entry.source, root: root)
            if entry.method == "GRPC" {
                guard Self.validRPC(entry.path) else { throw AgentError.launchFailed("Expected package.Service/Method for " + entry.name) }
                if let proto = entry.protoFile { _ = try Self.projectFile(proto, root: root) }
                continue
            }
            guard entry.path.hasPrefix("/"), !entry.path.hasPrefix("//"), (Self.methods.contains(entry.method) || entry.method == "GRAPHQL") else {
                throw AgentError.launchFailed("Invalid method or relative request path: " + entry.id)
            }
        }
        for path in composeFiles ?? [] {
            let url = try Self.projectFile(path, root: root)
            guard ["yaml","yml"].contains(url.pathExtension.lowercased()) else { throw AgentError.launchFailed("Expected a Compose YAML file.") }
        }
    }

    public static let methods = ["GET","POST","PUT","PATCH","DELETE","HEAD","OPTIONS"]
    public func composeArguments(projectID: UUID) -> [String] {
        ["compose", "-p", "marika-" + projectID.uuidString.lowercased()] +
        (composeFiles ?? []).flatMap { ["-f", $0] } + (profiles ?? []).flatMap { ["--profile", $0] }
    }

    public static func parseHeaders(_ headers: String) throws -> [String: String] {
        var parsed: [String: String] = [:]
        var names = Set<String>()
        let whitespace = CharacterSet(charactersIn: " \t")
        let token = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        for raw in headers.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            if raw.trimmingCharacters(in: whitespace).isEmpty { continue }
            let fields = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw AgentError.launchFailed("Write one Name: value header per line.") }
            let name = fields[0].trimmingCharacters(in: whitespace)
            let value = fields[1].trimmingCharacters(in: whitespace)
            guard !name.isEmpty, name.unicodeScalars.allSatisfy({ token.contains($0) }) else {
                throw AgentError.launchFailed("Header names can contain letters, numbers and HTTP token punctuation, without spaces.")
            }
            guard value.unicodeScalars.allSatisfy({ $0.value == 9 || ($0.value >= 32 && $0.value != 127) }) else {
                throw AgentError.launchFailed("Header values cannot contain control characters.")
            }
            // URLRequest treats names case-insensitively. Reject duplicates rather than let
            // dictionary iteration choose which value is sent.
            guard names.insert(name.lowercased()).inserted else {
                throw AgentError.launchFailed("Header \(name) is repeated. Use one line per header.")
            }
            parsed[name] = value
        }
        return parsed
    }

    public static func send(base: String, path: String, method: String, headers: String, body: String) async throws -> String {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("{"), !path.contains("}"),
              let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path),
              ["http","https"].contains(url.scheme), url.host != nil else {
            throw AgentError.launchFailed("Enter a base URL and replace any placeholders in the request path.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        for (name, value) in try parseHeaders(headers) { request.setValue(value, forHTTPHeaderField: name) }
        if !body.isEmpty { request.httpBody = Data(body.utf8) }
        let start = Date()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        var data = Data()
        for try await byte in stream {
            data.append(byte)
            if data.count > 1_000_000 { break }
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let truncated = data.count > 1_000_000
        let content: String
        if let json = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted,.sortedKeys]) {
            content = String(decoding: pretty, as: UTF8.self)
        } else { content = String(decoding: data.prefix(1_000_000), as: UTF8.self) }
        let fields = (response as? HTTPURLResponse)?.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n") ?? ""
        return "HTTP \(code) · \(Int(Date().timeIntervalSince(start) * 1000)) ms\n\(fields)\n\n\(content)" + (truncated ? "\n[Preview truncated]" : "")
    }
}

extension APICollection {
    public static func differences(_ first: String, _ second: String) -> String {
        func payload(_ value: String) -> String {
            guard let boundary = value.range(of: "\n\n") else { return value }
            return String(value[boundary.upperBound...])
        }
        let left = payload(first), right = payload(second)
        if left == right { return "Response bodies match." }
        guard let a = try? JSONDecoder().decode(JSONValue.self, from: Data(left.utf8)),
              let b = try? JSONDecoder().decode(JSONValue.self, from: Data(right.utf8)) else {
            return "Response bodies differ."
        }
        var paths: [String] = []
        func compare(_ a: JSONValue?, _ b: JSONValue?, _ path: String) {
            guard a != b, paths.count < 40 else { return }
            switch (a, b) {
            case let (.object(x), .object(y)):
                for key in Set(x.keys).union(y.keys).sorted() { compare(x[key], y[key], path + "." + key) }
            case let (.array(x), .array(y)):
                for i in 0..<max(x.count,y.count) where paths.count < 40 {
                    compare(i < x.count ? x[i] : nil, i < y.count ? y[i] : nil, path + "[\(i)]")
                }
            default: paths.append(path)
            }
        }
        compare(a, b, "$")
        return paths.isEmpty ? "JSON values match." : "Changed fields · " + paths.joined(separator: ", ")
    }
}

extension APIEndpoint {
    /// Split the origin and encoded request target without sending anything.
    public static func requestDraft(method: String, address: String) throws -> APIEndpoint {
        guard var url = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw AgentError.launchFailed("Enter a complete HTTP or HTTPS URL without credentials or a fragment.")
        }
        let path = url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath
        let query = url.percentEncodedQuery.map { "?" + $0 } ?? ""
        url.scheme = url.scheme?.lowercased()
        url.path = ""; url.query = nil
        guard let origin = url.string else { throw AgentError.launchFailed("Invalid URL.") }
        return APIEndpoint(name: method + " " + host + path, method: method, path: path + query,
                           source: "", target: origin, manualID: UUID())
    }
}
