import Foundation

public struct IPhoneAppSettings: Codable, Hashable, Sendable {
    public var projectPath = ""
    public var scheme = ""
    public var simulatorID = ""
    public init() {}
}

public struct XcodeProject: Identifiable, Hashable, Sendable {
    public let path: String
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
    public init(path: String) { self.path = path }
    public var arguments: [String] { [path.hasSuffix(".xcworkspace") ? "-workspace" : "-project", path] }
}

public enum IPhoneBuildAction: String, CaseIterable, Sendable { case build = "Build", test = "Test", run = "Build & Run" }

public struct XcodeDiagnostic: Identifiable, Sendable {
    public let path: String
    public let line: Int
    public let severity: String
    public let message: String
    public var id: String { "\(path):\(line):\(severity):\(message)" }
    public static func parse(_ output: String) -> [Self] {
        guard let pattern = try? NSRegularExpression(pattern: #"^(/.+?):(\d+):(?:\d+:)? (error|warning): (.+)$"#, options: [.anchorsMatchLines]) else { return [] }
        var seen = Set<String>()
        return pattern.matches(in: output, range: NSRange(output.startIndex..., in: output)).compactMap { match in
            let text = output as NSString
            let item = Self(path: text.substring(with: match.range(at: 1)), line: Int(text.substring(with: match.range(at: 2))) ?? 1,
                            severity: text.substring(with: match.range(at: 3)), message: text.substring(with: match.range(at: 4)))
            return seen.insert(item.id).inserted ? item : nil
        }
    }
}

public struct IPhoneBuildResult: Sendable {
    public var succeeded: Bool
    public var output: String
    public var appPath: String?
    public var bundleID: String?
    public var resultPath: String?
    public var diagnostics: [XcodeDiagnostic] { XcodeDiagnostic.parse(output) }
    public init(succeeded: Bool, output: String, appPath: String? = nil, bundleID: String? = nil, resultPath: String? = nil) {
        self.succeeded = succeeded; self.output = output; self.appPath = appPath; self.bundleID = bundleID; self.resultPath = resultPath
    }
}

/// Uses a full local Xcode without changing the user's system-wide developer selection.
public enum AppleToolchain {
    public static func environment(_ input: [String: String], selected: String? = nil,
                                   exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> [String: String] {
        var output = input
        if input["DEVELOPER_DIR"]?.isEmpty == false { return output }
        let current = selected ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        let candidates = [current, "/Applications/Xcode.app/Contents/Developer", "/Applications/Xcode-beta.app/Contents/Developer"].compactMap { $0 }
        if let full = candidates.first(where: { exists($0 + "/usr/bin/xcodebuild") }) { output["DEVELOPER_DIR"] = full }
        return output
    }
}
