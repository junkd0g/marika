import Foundation

public enum DevicePlatform: String, Codable, CaseIterable, Sendable { case ios = "iOS", android = "Android" }

public struct DeviceTarget: Codable, Hashable, Identifiable, Sendable {
    public var platform: DevicePlatform
    public var identifier: String
    public var name: String
    public var state: String
    public var runtime: String
    public var physical: Bool
    public var deviceTypeIdentifier: String?
    public var id: String { platform.rawValue + ":" + identifier }
    public var isReady: Bool { platform == .ios ? state == "Booted" : state == "device" }
    public init(platform: DevicePlatform, identifier: String, name: String, state: String, runtime: String = "", physical: Bool = false, deviceTypeIdentifier: String? = nil) {
        self.platform = platform; self.identifier = identifier; self.name = name
        self.state = state; self.runtime = runtime; self.physical = physical
        self.deviceTypeIdentifier = deviceTypeIdentifier
    }
}

public struct DeviceSettings: Codable, Hashable, Sendable {
    public var selectedID: String?
    public var agentAccess = false
    public init() {}
}

public struct DeviceInventory: Sendable {
    public var devices: [DeviceTarget] = []
    public var notices: [String] = []
    public init() {}
}

public struct DeviceFrame: Sendable {
    public var png: Data
    public var width: Double
    public var height: Double
    public var inputAvailable = true
    public init(png: Data, width: Double, height: Double) { self.png = png; self.width = width; self.height = height }
}

public enum DeviceAction: Sendable {
    case boot, shutdown, home
    case install(String), launch(String), openURL(String), text(String)
    case tap(Int, Int), swipe(Int, Int, Int, Int)
}

public enum DeviceCommands {
    public static func simulators(_ data: Data) throws -> [DeviceTarget] {
        let json = try JSONValue(parsing: data)
        guard let groups = json["devices"]?.object else { throw AgentError.launchFailed("Xcode returned an invalid simulator list.") }
        return groups.flatMap { runtime, values in
            guard runtime.contains("iOS") else { return [DeviceTarget]() }
            return (values.array ?? []).compactMap { row -> DeviceTarget? in
                guard row["isAvailable"]?.bool != false, let id = row["udid"]?.string, let name = row["name"]?.string else { return nil }
                return DeviceTarget(platform: .ios, identifier: id, name: name, state: row["state"]?.string ?? "Unknown",
                                    runtime: runtime.components(separatedBy: ".").last ?? runtime, deviceTypeIdentifier: row["deviceTypeIdentifier"]?.string)
            }
        }.sorted { $0.name < $1.name }
    }
    public static func android(_ text: String) -> [DeviceTarget] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 2, words[0] != "List", !words[0].hasPrefix("*"), ["device", "offline", "unauthorized"].contains(words[1]) else { return nil }
            let model = words.first { $0.hasPrefix("model:") }.map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            return DeviceTarget(platform: .android, identifier: words[0], name: model ?? words[0], state: words[1], physical: !words[0].hasPrefix("emulator-"))
        }
    }

    public static func arguments(_ action: DeviceAction, target: DeviceTarget) throws -> (String, [String]) {
        let id = target.identifier
        guard !id.isEmpty, id.count <= 200, !id.hasPrefix("-"), id.range(of: #"^[A-Za-z0-9._:\-]+$"#, options: .regularExpression) != nil else {
            throw AgentError.launchFailed("Select a valid device.")
        }
        func value(_ text: String, limit: Int = 4096) throws -> String {
            guard !text.isEmpty, text.count <= limit, !text.hasPrefix("-"), !text.contains("\0"), !text.contains("\n") else { throw AgentError.launchFailed("Enter a valid device action value.") }
            return text
        }
        func coordinate(_ n: Int) throws -> String {
            guard (0...20000).contains(n) else { throw AgentError.launchFailed("Coordinates must be between 0 and 20000.") }
            return String(n)
        }
        let sim = ["simctl"], adb = ["-s", id], hid = ["ui"]
        if target.platform == .ios {
            switch action {
            case .boot: return ("xcrun", sim + ["boot", id])
            case .shutdown: return ("xcrun", sim + ["shutdown", id])
            case .install(let path): return ("xcrun", sim + ["install", id, try value(path)])
            case .launch(let bundle): return ("xcrun", sim + ["launch", id, try value(bundle)])
            case .openURL(let url): return ("xcrun", sim + ["openurl", id, try value(url)])
            case .home: return ("idb", hid + ["button", "HOME", "--udid", id])
            case .text(let text): return ("idb", hid + ["text", try value(text), "--udid", id])
            case .tap(let x, let y): return ("idb", hid + ["tap", try coordinate(x), try coordinate(y), "--udid", id])
            case .swipe(let x, let y, let endX, let endY):
                return ("idb", hid + ["swipe", try coordinate(x), try coordinate(y), try coordinate(endX), try coordinate(endY), "--duration", "0.3", "--udid", id])
            }
        }
        switch action {
        case .boot: throw AgentError.launchFailed("Start the Android virtual device in Android Studio, then refresh Devices.")
        case .shutdown:
            guard !target.physical else { throw AgentError.launchFailed("Shut down a physical device using its own power controls.") }
            return ("adb", adb + ["emu", "kill"])
        case .install(let path): return ("adb", adb + ["install", "-r", try value(path)])
        case .launch(let bundle):
            let package = try value(bundle)
            guard package.range(of: #"^[A-Za-z0-9_.]+$"#, options: .regularExpression) != nil else { throw AgentError.launchFailed("Enter an Android package identifier.") }
            return ("adb", adb + ["shell", "monkey", "-p", package, "-c", "android.intent.category.LAUNCHER", "1"])
        case .openURL(let url): return ("adb", adb + ["shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", WorkspaceRuntime.quote(try value(url))])
        case .text(let text):
            let text = try value(text)
            guard text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else {
                throw AgentError.launchFailed("ADB text input supports ASCII here. Use the device keyboard for other characters.")
            }
            return ("adb", adb + ["shell", "input", "text", WorkspaceRuntime.quote(text.replacingOccurrences(of: " ", with: "%s"))])
        case .home: return ("adb", adb + ["shell", "input", "keyevent", "KEYCODE_HOME"])
        case .tap(let x, let y): return ("adb", adb + ["shell", "input", "tap", try coordinate(x), try coordinate(y)])
        case .swipe(let x, let y, let endX, let endY):
            return ("adb", adb + ["shell", "input", "swipe", try coordinate(x), try coordinate(y), try coordinate(endX), try coordinate(endY), "300"])
        }
    }
}
