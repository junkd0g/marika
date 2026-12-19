import Foundation

public struct PocketConnection: Codable, Sendable {
    public var endpoint: String
    public var fingerprint: String
    public var token: String
    public var name: String
    public var relay: PocketRelayConfiguration?
    public init(endpoint: String, fingerprint: String, token: String, name: String, relay: PocketRelayConfiguration? = nil) {
        self.endpoint = endpoint; self.fingerprint = fingerprint; self.token = token; self.name = name
        self.relay = relay
    }
}

public struct PocketSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var projectIDs: [UUID] = []
    public var connectionMode: PocketConnectionMode?
    public init() {}
}

public enum PocketConnectionMode: String, Codable, CaseIterable, Sendable { case internet = "Internet", local = "Local network" }

public struct PocketRelayConfiguration: Codable, Equatable, Sendable {
    public var url: String
    public var roomID: String
    public var accessKey: String
    public var encryptionKey: Data
    public init(url: String, roomID: String, accessKey: String, encryptionKey: Data) {
        self.url = url; self.roomID = roomID; self.accessKey = accessKey; self.encryptionKey = encryptionKey
    }
    public func validate(allowTestLoopback: Bool = false) throws {
        guard let address = URL(string: url), let host = address.host, !host.isEmpty,
              address.user == nil, address.password == nil, address.query == nil, address.fragment == nil,
              address.scheme == "wss" || (allowTestLoopback && address.scheme == "ws" && ["127.0.0.1", "localhost"].contains(host)),
              roomID.range(of: #"^[a-f0-9]{32}$"#, options: .regularExpression) != nil,
              accessKey.utf8.count >= 32, accessKey.utf8.count <= 512,
              !accessKey.contains("\r"), !accessKey.contains("\n"), encryptionKey.count == 32 else { throw URLError(.badURL) }
    }
    public func socketURL(role: String) throws -> URL {
        guard ["desktop", "phone"].contains(role), var address = URLComponents(string: url) else { throw URLError(.badURL) }
        address.path = address.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "/connect/\(roomID)" : address.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/connect/\(roomID)"
        if !address.path.hasPrefix("/") { address.path = "/" + address.path }
        address.queryItems = [URLQueryItem(name: "role", value: role)]
        guard let value = address.url else { throw URLError(.badURL) }
        return value
    }
}

public struct PocketPairing: Codable, Sendable {
    public var endpoint: String
    public var fingerprint: String
    public var code: String
    public var expiresAt: Date
    public var sessionID: UUID?
    public var relay: PocketRelayConfiguration?
    public init(endpoint: String, fingerprint: String, code: String, expiresAt: Date, sessionID: UUID?, relay: PocketRelayConfiguration? = nil) {
        self.endpoint = endpoint; self.fingerprint = fingerprint; self.code = code; self.expiresAt = expiresAt; self.sessionID = sessionID
        self.relay = relay
    }
    public func link() throws -> URL {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(self).base64EncodedString()
        var url = URLComponents(); url.scheme = "marika-pocket"; url.host = "pair"
        url.queryItems = [URLQueryItem(name: "data", value: payload)]
        guard let value = url.url else { throw URLError(.badURL) }
        return value
    }
    public static func parse(_ url: URL) throws -> Self {
        guard url.scheme == "marika-pocket", url.host == "pair",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "data" })?.value,
              raw.count < 8192, let data = Data(base64Encoded: raw) else { throw URLError(.badURL) }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let value = try decoder.decode(Self.self, from: data)
        if let relay = value.relay {
            try relay.validate()
            guard value.endpoint == relay.url, value.code.count >= 24 else { throw URLError(.badURL) }
            return value
        }
        guard let endpoint = URL(string: value.endpoint), endpoint.scheme == "https", endpoint.user == nil, endpoint.password == nil,
              endpoint.path == "/pocket", endpoint.host != nil, value.fingerprint.count == 64,
              value.fingerprint.allSatisfy(\.isHexDigit), value.code.count >= 24 else { throw URLError(.badURL) }
        return value
    }
}

public struct PocketRequest: Codable, Sendable {
    public var operation: String
    public var token: String?
    public var code: String?
    public var deviceName: String?
    public var sessionID: UUID?
    public var projectID: UUID?
    public var text: String?
    public var requestID: UUID?
    public var approvalID: String?
    public var decision: String?
    public var answers: [String: [String]]?
    public var revision: String?
    public var workflowRunID: UUID?
    public var pushToken: String?
    public var remoteFrameID: UUID?
    public var remoteInput: [RemoteSpaceInput]?
    public init(_ operation: String) { self.operation = operation }
}

public struct PocketResponse: Codable, Sendable {
    public var error: String?
    public var token: String?
    public var snapshot: PocketSnapshot?
    public var conversation: PocketConversation?
    public var sessionID: UUID?
    public var relay: PocketRelayConfiguration?
    public var update: PocketConversationUpdate?
    public var unchanged: Bool?
    public var messageID: String?
    public var review: PocketReview?
    public var workflow: PocketWorkflowReview?
    public var remoteFrame: RemoteSpaceFrame?
    public var remoteSpaceName: String?
    public init(error: String? = nil) { self.error = error }
}

public struct RemoteSpaceFrame: Codable, Sendable {
    public let id: UUID
    public let jpeg: Data
    public let width: Int
    public let height: Int

    public static let maximumImageBytes = 600_000

    public init(id: UUID = UUID(), jpeg: Data, width: Int, height: Int) {
        self.id = id; self.jpeg = jpeg; self.width = width; self.height = height
    }
}

public struct RemoteSpaceInput: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case leftDown, leftUp, leftDragged, rightDown, rightUp, scroll, keyDown, keyUp
    }

    public let kind: Kind
    public var x: Double?
    public var y: Double?
    public var deltaX: Double?
    public var deltaY: Double?
    public var clickCount: Int?
    public var keyCode: UInt16?
    public var characters: String?
    public var unmodifiedCharacters: String?
    public var modifiers: UInt64 = 0

    public static let maximumBatchSize = 48

    public init(_ kind: Kind) { self.kind = kind }

    public var isValid: Bool {
        // AppKit's Shift, Control, Option and Command bits.
        guard modifiers & ~UInt64(0x1E0000) == 0 else { return false }
        switch kind {
        case .keyDown, .keyUp:
            return keyCode.map { $0 <= 127 } == true && characters.map { $0.utf8.count <= 256 } == true
                && unmodifiedCharacters.map { $0.utf8.count <= 256 } == true
        default:
            guard let x, let y, (0...1).contains(x), (0...1).contains(y) else { return false }
            if kind == .scroll {
                return deltaX.map { (-800...800).contains($0) } == true && deltaY.map { (-800...800).contains($0) } == true
            }
            return (1...3).contains(clickCount ?? 1)
        }
    }
}

public struct PocketSnapshot: Codable, Sendable {
    public var name: String
    public var projects: [PocketProject]
    public var chats: [PocketChat]
    public var selectedSessionID: UUID?
    public var workflows: [PocketWorkflow]?
    public init(name: String, projects: [PocketProject], chats: [PocketChat], selectedSessionID: UUID?) {
        self.name = name; self.projects = projects; self.chats = chats; self.selectedSessionID = selectedSessionID
    }
}

public struct PocketWorkflow: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case ready, running, approval, completed, failed, interrupted, cancelled }
    public let id: UUID
    public let projectID: UUID
    public let name: String
    public let status: Status
    public let revision: String
    public let updatedAt: Date
    public init(id: UUID, projectID: UUID, name: String, status: Status, revision: String, updatedAt: Date) {
        self.id = id; self.projectID = projectID; self.name = name; self.status = status; self.revision = revision; self.updatedAt = updatedAt
    }
}

public struct PocketWorkflowReview: Codable, Sendable {
    public struct Step: Codable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let status: String
        public let output: String
        public let sourceDigest: String?
        public let sessionID: UUID?
        public init(id: UUID, name: String, status: String, output: String, sourceDigest: String?, sessionID: UUID?) {
            self.id = id; self.name = name; self.status = status; self.output = output; self.sourceDigest = sourceDigest; self.sessionID = sessionID
        }
    }
    public let workflow: PocketWorkflow
    public let steps: [Step]
    public let error: String?
    public init(workflow: PocketWorkflow, steps: [Step], error: String?) {
        self.workflow = workflow; self.steps = steps; self.error = error
    }
}
public struct PocketProject: Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public init(id: UUID, name: String) { self.id = id; self.name = name }
}
public struct PocketChat: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var projectID: UUID
    public var title: String
    public var provider: String
    public var phase: String
    public var activity: String?
    public var updatedAt: Date
    public init(id: UUID, projectID: UUID, title: String, provider: String, phase: String, activity: String?, updatedAt: Date) {
        self.id = id; self.projectID = projectID; self.title = title; self.provider = provider; self.phase = phase; self.activity = activity; self.updatedAt = updatedAt
    }
}
public struct PocketMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var role: String
    public var text: String
    public var date: Date
    public init(id: String, role: String, text: String, date: Date) { self.id = id; self.role = role; self.text = text; self.date = date }
}
public struct PocketApproval: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var canApprove: Bool
    public var plan: String?
    public var questions: [PocketQuestion]?
    public init(id: String, title: String, detail: String, canApprove: Bool, plan: String? = nil, questions: [PocketQuestion]? = nil) {
        self.id = id; self.title = title; self.detail = detail; self.canApprove = canApprove
        self.plan = plan; self.questions = questions
    }
}

public struct PocketQuestion: Codable, Equatable, Sendable, Identifiable {
    public struct Option: Codable, Equatable, Sendable, Identifiable {
        public var id: String { answer }
        public let label: String
        public let detail: String
        public let answer: String
        public init(label: String, detail: String, answer: String) {
            self.label = label; self.detail = detail; self.answer = answer
        }
    }

    public let id: String
    public let title: String
    public let prompt: String
    public let options: [Option]
    public let multiple: Bool
    public let optional: Bool
    public let freeText: Bool
    public let defaults: [String]

    public init(id: String, title: String, prompt: String, options: [Option], multiple: Bool, optional: Bool, freeText: Bool, defaults: [String]) {
        self.id = id; self.title = title; self.prompt = prompt; self.options = options
        self.multiple = multiple; self.optional = optional; self.freeText = freeText; self.defaults = defaults
    }
}

public struct PocketReview: Codable, Sendable {
    public struct Item: Codable, Sendable, Identifiable {
        public let id: UUID
        public let title: String
        public let body: String
        public init(id: UUID, title: String, body: String) {
            self.id = id; self.title = title; self.body = body
        }
    }
    public let plans: [Item]
    public let checks: [Item]
    public let baseCommit: String?
    public let changedFiles: [String]
    public let diff: String?
    public let diffTruncated: Bool

    public init(plans: [Item], checks: [Item], baseCommit: String?, changedFiles: [String], diff: String?, diffTruncated: Bool) {
        self.plans = plans; self.checks = checks; self.baseCommit = baseCommit
        self.changedFiles = changedFiles; self.diff = diff; self.diffTruncated = diffTruncated
    }
}
public struct PocketConversation: Codable, Sendable {
    public var chat: PocketChat
    public var messages: [PocketMessage]
    public var approval: PocketApproval?
    public var revision: String?
    public var streamID: UUID?
    public var version: UInt64?
    public init(chat: PocketChat, messages: [PocketMessage], approval: PocketApproval?, revision: String? = nil, streamID: UUID? = nil, version: UInt64? = nil) {
        self.chat = chat; self.messages = messages; self.approval = approval; self.revision = revision; self.streamID = streamID; self.version = version
    }
}

/// A bounded transcript update. Unchanged message bodies are not sent again.
public struct PocketConversationUpdate: Codable, Sendable {
    public var revision: String
    public var chat: PocketChat
    public var messages: [PocketMessage]
    public var messageIDs: [String]
    public var approval: PocketApproval?
    public var streamID: UUID?
    public var version: UInt64?
    public init(current: PocketConversation, previous: PocketConversation?) {
        revision = current.revision ?? ""
        streamID = current.streamID; version = current.version
        chat = current.chat; messageIDs = current.messages.map(\.id); approval = current.approval
        let old = Dictionary(uniqueKeysWithValues: (previous?.messages ?? []).map { ($0.id, $0) })
        messages = current.messages.filter { old[$0.id] != $0 }
    }
    public func applying(to previous: PocketConversation?) -> PocketConversation? {
        guard previous == nil || previous?.chat.id == chat.id else { return nil }
        var values = Dictionary(uniqueKeysWithValues: (previous?.messages ?? []).map { ($0.id, $0) })
        for message in messages { values[message.id] = message }
        let ordered = messageIDs.compactMap { values[$0] }
        guard ordered.count == messageIDs.count else { return nil }
        return PocketConversation(chat: chat, messages: ordered, approval: approval, revision: revision, streamID: streamID, version: version)
    }
}
