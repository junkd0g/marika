import Foundation

extension APICollection {
    static func validRPC(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_][\w.]*/[A-Za-z_]\w*$"#, options: .regularExpression) != nil
    }

    public static func execute(_ entry: APIEndpoint, base: String, headers: String, root: URL, environment: [String: String]) async throws -> String {
        if entry.method == "GRPC" { return try await rpc(entry, base: base, headers: headers, root: root, environment: environment) }
        if entry.method == "GRAPHQL" {
            guard let document = entry.body, !document.isEmpty else { throw AgentError.launchFailed("Enter a GraphQL operation.") }
            let variables = entry.variables?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let values = try JSONSerialization.jsonObject(with: Data((variables.isEmpty ? "{}" : variables).utf8)) as? [String: Any] else {
                throw AgentError.launchFailed("GraphQL variables must be a JSON object.")
            }
            var request: [String: Any] = ["query": document, "variables": values]
            if let name = entry.operationName, !name.isEmpty { request["operationName"] = name }
            let payload = try JSONSerialization.data(withJSONObject: request)
            let fields = try parseHeaders(headers)
            let names = Set(fields.keys.map { $0.lowercased() })
            var requestHeaders = headers
            if !names.contains("content-type") { requestHeaders += "\nContent-Type: application/json" }
            if !names.contains("accept") { requestHeaders += "\nAccept: application/graphql-response+json, application/json;q=0.9" }
            return try await send(base: base, path: entry.path, method: "POST", headers: requestHeaders,
                                  body: String(decoding: payload, as: UTF8.self))
        }
        return try await send(base: base, path: entry.path, method: entry.method, headers: headers, body: entry.body ?? "")
    }

    private static func rpc(_ entry: APIEndpoint, base: String, headers: String, root: URL, environment: [String: String]) async throws -> String {
        guard let binary = ShellEnvironment.locate("grpcurl", in: environment) else { throw AgentError.launchFailed("Install grpcurl with brew install grpcurl to send RPCs.") }
        guard validRPC(entry.path), let url = URLComponents(string: base), let host = url.host, !host.isEmpty,
              let scheme = url.scheme, ["grpc","grpcs","http","https"].contains(scheme), url.path.isEmpty || url.path == "/" else {
            throw AgentError.launchFailed("Enter grpc://host:port or grpcs://host:port and a package.Service/Method.")
        }
        let tls = ["https","grpcs"].contains(scheme)
        var args = ["-max-time","30","-max-msg-sz","1048576","-expand-headers"]
        if !tls { args += ["-plaintext"] }
        if let proto = entry.protoFile {
            let file = try projectFile(proto, root: root)
            let directory = root.resolvingSymlinksInPath().standardizedFileURL
            var importDirectories: [String] = []
            for path in (entry.importPaths ?? []) {
                let dir = directory.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
                guard (dir.path == directory.path || dir.path.hasPrefix(directory.path + "/")),
                      (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    throw AgentError.launchFailed("Invalid proto import directory: " + path)
                }
                importDirectories.append(dir.path)
            }
            importDirectories += [directory.path, file.deletingLastPathComponent().path]
            var seen = Set<String>()
            for path in importDirectories where seen.insert(path).inserted {
                args += ["-import-path", path]
            }
            args += ["-proto", file.path]
        }
        var env = environment
        for (index, field) in try parseHeaders(headers).enumerated() {
            let key = "MARIKA_RPC_METADATA_\(index)"
            env[key] = field.value
            args += ["-H", field.key + ": " + "${" + key + "}"]
        }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
        let body = entry.body ?? ""
        args += ["-d", "@", address + ":" + String(url.port ?? (tls ? 443 : 80)), entry.path]
        let inputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("marika-rpc-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: inputDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: inputDirectory) }
        let input = inputDirectory.appendingPathComponent("message")
        try Data((body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : body).utf8).write(to: input, options: .withoutOverwriting)
        let start = Date()
        let result = try await Command.run(binary, args, workingDirectory: root, environment: env, timeout: 35,
                                           outputLimit: 1_000_000, inputFile: input)
        let status = result.succeeded ? "OK" : "Failed (\(result.status))"
        return "gRPC \(status) · \(Int(Date().timeIntervalSince(start) * 1000)) ms\n\n" + String((result.output + result.errorOutput).prefix(1_000_000))
    }
}
