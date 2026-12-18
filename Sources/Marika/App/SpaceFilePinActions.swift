import AppKit
import MarikaCore

extension AppModel {
    func pinFile(_ path: String, root: URL, projectID: UUID) throws {
        guard let project = project(id: projectID), project.runtime == nil, let spaceID = project.spaceID else {
            throw AgentError.launchFailed("Open a local project to pin a file.")
        }
        let repository = root.standardizedFileURL.path
        let isPrimary = repository == project.url.standardizedFileURL.path
        guard isPrimary || (project.repositoryPaths ?? []).contains(repository) else {
            throw AgentError.launchFailed("This file’s repository is unavailable.")
        }
        let pin = SpaceFilePin(projectID: projectID, path: path, repositoryPath: isPrimary ? nil : repository)
        _ = try pin.excerpt(in: root)
        editSpaceContent { workspace in
            guard let index = workspace.spaces.firstIndex(where: { $0.id == spaceID }),
                  !workspace.spaces[index].pinnedFiles.contains(where: {
                      $0.projectID == projectID && $0.repositoryPath == pin.repositoryPath && $0.path == path
                  }) else { return }
            workspace.spaces[index].pinnedFiles.append(pin)
        }
    }

    func updatePinNote(_ id: UUID, in spaceID: UUID, note: String) {
        editSpaceContent { workspace in
            guard let space = workspace.spaces.firstIndex(where: { $0.id == spaceID }),
                  let pin = workspace.spaces[space].pinnedFiles.firstIndex(where: { $0.id == id }) else { return }
            workspace.spaces[space].pinnedFiles[pin].note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
        }
    }

    func removePin(_ id: UUID, from spaceID: UUID) {
        editSpaceContent { workspace in
            guard let space = workspace.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
            workspace.spaces[space].pinnedFiles.removeAll { $0.id == id }
        }
    }

    func openPinnedFile(_ pin: SpaceFilePin) throws {
        guard let project = project(id: pin.projectID), project.spaceID == selectedSpace.id else {
            throw AgentError.launchFailed("This pin’s project is unavailable.")
        }
        let root = try pinnedFileRoot(pin, project: project)
        _ = try pin.file(in: root)
        openProject(project, tab: .code)
        openLocation(path: pin.path, line: 1, root: root)
    }

    func usePinnedFileInChat(_ pin: SpaceFilePin) async throws {
        guard let session = selectedSession, let chatProject = project(for: session),
              chatProject.spaceID == selectedSpace.id, let controller = controllers[session.id] else {
            throw AgentError.launchFailed("Open a chat in this Space first.")
        }
        let spaceID = selectedSpace.id
        let file = try await contextFile(from: pin, in: spaceID, caller: session)
        guard selectedSessionID == session.id, selectedSpace.id == spaceID else {
            throw AgentError.launchFailed("The selected chat changed. Choose the file again to add it to this chat.")
        }
        try addContextFile(file, to: controller)
        selectProjectTab(.conversation)
        composerFocusRequest = UUID()
    }

    func contextPins(for session: SessionMeta) -> [SpaceFilePin] {
        guard let spaceID = project(for: session)?.spaceID,
              let space = workspace.spaces.first(where: { $0.id == spaceID }) else { return [] }
        return space.pinnedFiles.filter { project(id: $0.projectID)?.spaceID == spaceID }
    }

    func addContextPin(_ pin: SpaceFilePin, to session: SessionController) async throws {
        guard let spaceID = project(for: session.meta)?.spaceID else {
            throw AgentError.launchFailed("Open a chat in this Space first.")
        }
        let file = try await contextFile(from: pin, in: spaceID, caller: session.meta)
        try addContextFile(file, to: session)
    }

    func addSavedFileContext(_ url: URL, to session: SessionController) async throws {
        guard let project = project(for: session.meta), project.runtime == nil else {
            throw AgentError.launchFailed("Open a local project to attach a file.")
        }
        let worktree = session.meta.agentTask?.workspace
        let candidates = worktree.map { [URL(fileURLWithPath: $0.workingPath)] } ?? project.repositoryURLs
        let resolved = FilePath.resolved(url.path)
        let roots = candidates.map { FilePath.resolved($0.path) }
        guard worktree?.status != .discarded,
              let root = roots.filter({ resolved.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else {
            throw AgentError.launchFailed("Choose a file inside this chat’s project or worktree.")
        }
        let path = String(resolved.dropFirst(root.count + 1))
        let source = SpaceFilePin(projectID: project.id, path: path)
        let excerpt = try await Task.detached { try source.excerpt(in: URL(fileURLWithPath: root)) }.value
        guard let latest = self.project(for: session.meta),
              worktree == session.meta.agentTask?.workspace,
              worktree != nil || latest.repositoryURLs.contains(where: { FilePath.resolved($0.path) == root }) else {
            throw AgentError.launchFailed("The chat’s checkout changed. Choose the file again.")
        }
        let registered = candidates.first { FilePath.resolved($0.path) == root }?.path ?? root
        try addContextFile(MessageContextFile(projectID: project.id, project: project.name, rootPath: registered,
                                              path: path, text: excerpt.text, truncated: excerpt.truncated), to: session)
    }

    private func addContextFile(_ file: MessageContextFile, to session: SessionController) throws {
        guard controllers[session.id] === session else { throw AgentError.launchFailed("This chat closed.") }
        let otherFiles = session.draftFiles.filter { ($0.projectID, $0.rootPath, $0.path) != (file.projectID, file.rootPath, file.path) }
        let bytes = (otherFiles + [file]).reduce(0) { $0 + $1.text.utf8.count + $1.note.utf8.count + $1.path.utf8.count }
        guard bytes <= 65_536 else { throw AgentError.launchFailed("File excerpts exceed 64 KB. Remove a file to add another.") }
        session.draftFiles = otherFiles + [file]
    }

    private func contextFile(from pin: SpaceFilePin, in spaceID: UUID, caller: SessionMeta) async throws -> MessageContextFile {
        guard let project = project(id: pin.projectID) else { throw AgentError.launchFailed("This pin’s project is unavailable.") }
        let root = try pinnedFileRoot(pin, project: project, caller: caller)
        let reference = try await readPinnedFile(pin, in: spaceID, caller: caller)
        return MessageContextFile(projectID: pin.projectID, project: project.name, rootPath: root.path, path: pin.path,
                                  pinID: pin.id, note: pin.note, text: reference["content"]?.string ?? "",
                                  truncated: reference["truncated"]?.bool == true)
    }

    func pinnedContext(_ arguments: JSONValue, project: Project, caller: SessionMeta) async throws -> JSONValue {
        guard let spaceID = project.spaceID, let space = workspace.spaces.first(where: { $0.id == spaceID }) else {
            return ["files": []]
        }
        if let requested = arguments["id"]?.string {
            guard let id = UUID(uuidString: requested), let pin = space.pinnedFiles.first(where: { $0.id == id }) else {
                throw AgentError.launchFailed("Choose a pinned file ID from this Space.")
            }
            return try await readPinnedFile(pin, in: spaceID, caller: caller)
        }
        return ["files": .array(space.pinnedFiles.compactMap { pin in
            guard let source = self.project(id: pin.projectID), source.spaceID == spaceID else { return nil }
            return ["id": .string(pin.id.uuidString), "project": .string(source.name), "path": .string(pin.path),
                    "repository": .string(pin.repositoryPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? source.name),
                    "note": .string(pin.note)]
        })]
    }

    private func readPinnedFile(_ pin: SpaceFilePin, in spaceID: UUID, caller: SessionMeta) async throws -> JSONValue {
        guard let project = project(id: pin.projectID), project.spaceID == spaceID,
              workspace.spaces.first(where: { $0.id == spaceID })?.pinnedFiles.contains(where: { $0.id == pin.id }) == true else {
            throw AgentError.launchFailed("This file is no longer pinned in this Space.")
        }
        let root = try pinnedFileRoot(pin, project: project, caller: caller)
        let excerpt = try await Task.detached { try pin.excerpt(in: root) }.value
        guard self.project(for: caller)?.spaceID == spaceID, self.project(id: pin.projectID)?.spaceID == spaceID,
              workspace.spaces.first(where: { $0.id == spaceID })?.pinnedFiles.contains(where: { $0.id == pin.id }) == true else {
            throw AgentError.launchFailed("The chat or file moved out of this Space.")
        }
        return ["project": .string(project.name), "path": .string(pin.path), "content": .string(excerpt.text),
                "truncated": .bool(excerpt.truncated)]
    }

    private func pinnedFileRoot(_ pin: SpaceFilePin, project: Project, caller: SessionMeta? = nil) throws -> URL {
        guard project.runtime == nil else {
            throw AgentError.launchFailed("Pinned files are available from local projects.")
        }
        if let repository = pin.repositoryPath {
            guard (project.repositoryPaths ?? []).contains(repository) else {
                throw AgentError.launchFailed("The pinned file’s repository was detached.")
            }
            return URL(fileURLWithPath: repository, isDirectory: true)
        }
        if let caller, caller.projectID == project.id, let worktree = caller.agentTask?.workspace {
            return URL(fileURLWithPath: worktree.workingPath, isDirectory: true)
        }
        return project.url
    }
}
