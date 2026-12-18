import Foundation

/// Imports editable route templates only. External references, credentials and scripts
/// in a spec are never resolved or executed. No network access is involved.
public enum OpenAPIRoutes {
    public static func read(_ data: Data) throws -> [APIEndpoint] {
        guard data.count <= 8 * 1024 * 1024 else { throw AgentError.launchFailed("Choose a JSON specification under 8 MB.") }
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = document["openapi"] as? String, version.hasPrefix("3."),
              let paths = document["paths"] as? [String: Any] else {
            throw AgentError.launchFailed("Choose an OpenAPI 3 JSON document with a paths section.")
        }
        var result: [APIEndpoint] = []
        let servers = document["servers"] as? [[String: Any]]
        let base = (servers?.first?["url"] as? String).flatMap { value -> String? in
            guard let url = URLComponents(string: value), ["http", "https"].contains(url.scheme),
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  url.host?.isEmpty == false, !value.contains("{") else { return nil }
            return value
        }
        for path in paths.keys.sorted() {
            guard path.hasPrefix("/"), !path.hasPrefix("//"), path.count <= 4096,
                  !path.contains(where: \.isWhitespace), let operations = paths[path] as? [String: Any] else { continue }
            for method in APICollection.methods {
                guard let operation = operations[method.lowercased()] as? [String: Any] else { continue }
                let title = operation["summary"] as? String ?? operation["operationId"] as? String ?? method + " " + path
                var request = APIRequestProtocol.http.makeRequest(name: String(title.prefix(180)), baseURL: base ?? "", path: path)
                request.method = method
                result.append(request)
            }
        }
        guard !result.isEmpty else { throw AgentError.launchFailed("No supported HTTP operations were found in paths.") }
        return result
    }
}
