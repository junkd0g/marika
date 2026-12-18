import Foundation

public struct StoreError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

/// Atomic local storage with a last known good backup. Corrupt data is never replaced silently.
public actor Store {
    public nonisolated let images: ImageAttachments
    public nonisolated let ticketMedia: TicketMediaStorage
    public nonisolated let root: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var protectedFiles: Set<URL> = []
    private var recoveryNotices: [String] = []

    public init(root: URL = Store.defaultRoot) {
        self.root = root
        images = ImageAttachments(directory: root.appendingPathComponent("attachments", isDirectory: true))
        ticketMedia = TicketMediaStorage(directory: root.appendingPathComponent("ticket-media", isDirectory: true))
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    public nonisolated static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marika", isDirectory: true)
    }

    public nonisolated var attachmentsDirectory: URL { root.appendingPathComponent("attachments", isDirectory: true) }
    public nonisolated var worktreesDirectory: URL { root.appendingPathComponent("worktrees", isDirectory: true) }
    private var workspaceURL: URL { root.appendingPathComponent("workspace.json") }
    private var transcriptsDirectory: URL { root.appendingPathComponent("transcripts", isDirectory: true) }

    private func transcriptURL(_ id: UUID) -> URL { transcriptsDirectory.appendingPathComponent("\(id.uuidString).json") }
    private func backupURL(_ url: URL) -> URL { url.appendingPathExtension("bak") }

    public func takeRecoveryNotices() -> [String] {
        defer { recoveryNotices.removeAll() }
        return recoveryNotices
    }

    /// Revalidate repaired files (or recover their backups) without replacing in-memory edits.
    public func retryFailedSaves() throws {
        for url in protectedFiles {
            if url == workspaceURL { let _: Workspace = try read(url, default: Workspace()) }
            else { let _: [TranscriptItem] = try read(url, default: []) }
        }
    }

    public func loadWorkspace() throws -> Workspace { try read(workspaceURL, default: Workspace()) }
    public func save(_ workspace: Workspace) throws { try write(workspace, to: workspaceURL) }
    public func loadTranscript(_ id: UUID) throws -> [TranscriptItem] { try read(transcriptURL(id), default: []) }
    public func saveTranscript(_ items: [TranscriptItem], for id: UUID) throws { try write(items, to: transcriptURL(id)) }

    private func codeReviewURL(_ id: UUID, projectID: UUID) -> URL {
        root.appendingPathComponent("code-reviews", isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true).appendingPathComponent(id.uuidString + ".json")
    }

    public func saveCodeReviewSnapshot(_ snapshot: CodeReviewSnapshot, id: UUID, projectID: UUID) throws {
        let url = codeReviewURL(id, projectID: projectID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try encoder.encode(snapshot).write(to: url, options: .atomic)
    }

    public func loadCodeReviewSnapshot(_ id: UUID, projectID: UUID) throws -> CodeReviewSnapshot {
        try decoder.decode(CodeReviewSnapshot.self, from: Data(contentsOf: codeReviewURL(id, projectID: projectID)))
    }

    public func validateCodeReviewReport(_ input: JSONValue, id: UUID, projectID: UUID) throws -> CodeReviewReport {
        try CodeReviewReport(json: input, snapshot: loadCodeReviewSnapshot(id, projectID: projectID))
    }

    public func codeReviewEvidence(_ finding: CodeReviewFinding, id: UUID, projectID: UUID) throws -> CodeReviewEvidence? {
        try finding.evidence(in: loadCodeReviewSnapshot(id, projectID: projectID))
    }

    public func deleteCodeReviewSnapshot(_ id: UUID, projectID: UUID) {
        try? FileManager.default.removeItem(at: codeReviewURL(id, projectID: projectID))
    }

    public func deleteCodeReviewSnapshots(projectID: UUID) {
        let directory = codeReviewURL(UUID(), projectID: projectID).deletingLastPathComponent()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Build local history off the main actor, preferring unsaved live results. No provider calls.
    public func usageHistory(in workspace: Workspace, liveTranscripts: [UUID: [TranscriptItem]] = [:]) async throws -> UsageHistory {
        var history = UsageHistory()
        for session in workspace.sessions {
            try Task.checkCancellation()
            await Task.yield()
            do {
                let items = try liveTranscripts[session.id] ?? loadTranscript(session.id)
                history.records += UsageHistory.records(session: session, items: items)
            } catch {
                history.unreadableConversations += 1
            }
        }
        return history
    }

    /// Search stays local and uses live buffers in preference to older saved transcripts.
    /// Reading a backup here is deliberately read-only; browsing history must not repair files.
    public func searchChatHistory(in workspace: Workspace, query: String, projectID: UUID? = nil,
                                  liveTranscripts: [UUID: [TranscriptItem]] = [:], limit: Int = 200) async throws -> ChatHistoryResults {
        guard !ChatHistorySearch.terms(query).isEmpty, limit > 0 else { return ChatHistoryResults() }
        let limit = min(limit, 500)
        let projects = Dictionary(workspace.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = ChatHistoryResults()
        for session in workspace.sessions where projectID == nil || session.projectID == projectID {
            try Task.checkCancellation()
            await Task.yield()
            guard let project = projects[session.projectID] else { continue }
            let items: [TranscriptItem]
            if let live = liveTranscripts[session.id] { items = live }
            else {
                let url = transcriptURL(session.id)
                do { items = try decoder.decode([TranscriptItem].self, from: Data(contentsOf: url)) }
                catch {
                    let originalError = error
                    do { items = try decoder.decode([TranscriptItem].self, from: Data(contentsOf: backupURL(url))) }
                    catch {
                        if !isMissing(originalError) || !isMissing(error) { result.unreadableConversations += 1 }
                        continue
                    }
                }
            }
            let found = try ChatHistorySearch.matches(in: items, session: session, project: project, query: query, limit: limit)
            result.totalMatches += found.totalMatches
            result.matches = ChatHistorySearch.newest(result.matches + found.matches, limit: limit)
        }
        return result
    }

    public func deleteTranscript(_ id: UUID) {
        let url = transcriptURL(id)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: backupURL(url))
        protectedFiles.remove(url)
    }

    private func read<Value: Codable>(_ url: URL, default fallback: Value) throws -> Value {
        let backup = backupURL(url)
        let manager = FileManager.default
        do {
            let value = try decoder.decode(Value.self, from: Data(contentsOf: url))
            protectedFiles.remove(url)
            return value
        } catch {
            let originalError = error
            do {
                let data = try Data(contentsOf: backup)
                let value = try decoder.decode(Value.self, from: data)
                // Keep the damaged original for manual inspection or recovery.
                if !isMissing(originalError) {
                    let damaged = url.deletingPathExtension().appendingPathExtension("corrupt-\(UUID().uuidString).json")
                    try manager.copyItem(at: url, to: damaged)
                }
                try data.write(to: url, options: .atomic)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                protectedFiles.remove(url)
                recoveryNotices.append("Recovered \(url.lastPathComponent) from its last good backup. The damaged original was kept in Saved Data.")
                return value
            } catch {
                if isMissing(originalError), isMissing(error) {
                    protectedFiles.remove(url)
                    return fallback
                }
                protectedFiles.insert(url)
                throw StoreError(message: "Couldn't load \(url.lastPathComponent) or recover its backup. Your saved files have been kept. Open Saved Data to restore a valid copy, then try again.\n\(error.localizedDescription)")
            }
        }
    }

    private func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
    }

    private func write<Value: Codable>(_ value: Value, to url: URL) throws {
        guard !protectedFiles.contains(url) else {
            throw StoreError(message: "Saving \(url.lastPathComponent) is paused to protect unreadable data. Restore it in Saved Data and reload it before saving.")
        }
        do {
            let data = try encoder.encode(value)
            let manager = FileManager.default
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            var backup = data
            do {
                backup = try Data(contentsOf: url)
                // Never rotate corrupt data over the last valid backup, even if load was skipped.
                do { _ = try decoder.decode(Value.self, from: backup) }
                catch {
                    protectedFiles.insert(url)
                    throw StoreError(message: "\(url.lastPathComponent) changed or became unreadable. Reload it before saving; its backup has been kept.")
                }
            } catch {
                if !isMissing(error) { throw error }
            }
            try backup.write(to: backupURL(url), options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL(url).path)
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw StoreError(message: "Couldn't save \(url.lastPathComponent). Your changes are still in memory.\n\(error.localizedDescription)")
        }
    }
}
