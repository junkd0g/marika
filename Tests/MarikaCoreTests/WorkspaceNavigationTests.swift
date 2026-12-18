import Foundation
import Testing
@testable import MarikaCore

struct WorkspaceNavigationTests {
    @Test func inspectorDefaultsToHiddenAndRestoresSavedChoice() throws {
        #expect(!ProjectLayout().showsInspector)
        var layout = ProjectLayout()
        layout.showsInspector = true
        let restored = try JSONDecoder().decode(ProjectLayout.self, from: JSONEncoder().encode(layout))
        #expect(restored.showsInspector)
    }

    @Test func requestEntryPreservesEncodedPathAndQueryForEditing() throws {
        let endpoint = try APIEndpoint.requestDraft(method: "POST", address: " HTTPS://example.org:8443/a%20b?tag=x%26y&tag=z ")
        let draft = APIRequestDraft(endpoint: endpoint, baseURL: "")
        #expect(draft.baseURL == "https://example.org:8443")
        #expect(draft.path == "/a%20b?tag=x%26y&tag=z")
        #expect(draft.method == "POST")
        #expect(draft.validationErrors.isEmpty)
        #expect(endpoint.manualID != nil)
        for invalid in ["file:///tmp/file", "https://user:secret@example.org/", "https://example.org/#fragment"] {
            #expect(throws: (any Error).self) { try APIEndpoint.requestDraft(method: "GET", address: invalid) }
        }
    }

    @Test func catalogCoversEveryTabAndFindsCommonTerms() {
        let tools = WorkspaceTool.library
        #expect(Set(tools.compactMap(\.panel)) == Set(ProjectPanel.allCases))
        #expect(Set(tools.map(\.id)).count == tools.count)
        #expect(tools.filter { $0.matches("Kubernetes logs") }.first?.panel == .containers)
        #expect(tools.filter { $0.matches("git diff") }.first?.panel == .changes)
        #expect(tools.filter { $0.matches("test cases") }.first?.panel == .qa)
    }

    @Test func pinsAreIndependentAndAnEmptySelectionSurvivesRestart() throws {
        let other = ProjectSpace.personal
        var space = ProjectSpace(name: "App")
        for item in space.pinnedTools { space.togglePin(item) }
        let restored = try JSONDecoder().decode(ProjectSpace.self, from: JSONEncoder().encode(space))
        #expect(restored.pinnedTools.isEmpty)
        #expect(other.pinnedTools.compactMap(\.panel) == [.design, .containers, .api])
        let code = try #require(WorkspaceTool.find("Code"))
        space.togglePin(code)
        for item in WorkspaceTool.library { space.recordTool(item) }
        space.recordTool(code)
        space.recordTool(code)
        #expect(space.recentTools?.first == code.id)
        #expect(Set(space.recentTools ?? []).count == 5)
        #expect(space.pinnedTools == [code])
    }

    @Test func newLayoutsPreserveExistingTabsAndUnsavedFiles() {
        var layout = ProjectLayout()
        layout.files = [EditorFileState(path: "Draft.swift", draft: "unsaved")]
        layout.openTab(.stats)
        for focus in WorkspaceFocus.allCases {
            let changed = focus.preset.applying(to: layout)
            #expect(changed.secondary != changed.panel)
            if focus == .incident {
                #expect(changed.showsServiceLogs == true && changed.panel == .containers)
                #expect(changed.secondary == nil)
            } else { #expect(changed.secondary != nil) }
            #expect(changed.openTabs.contains(.stats))
            #expect(changed.files == layout.files)
        }
    }

    @Test func chatIntentDoesNotAlterPermissionsOrSlashCommands() throws {
        let input = UserInput(text: "Explain the cache")
        var meta = SessionMeta(projectID: UUID(), agent: .codex, mode: .ask)
        meta.chatIntent = .plan
        let saved = try JSONDecoder().decode(SessionMeta.self, from: JSONEncoder().encode(meta))
        #expect(saved.mode == .ask && saved.chatIntent == .plan)
        #expect(ChatIntent.build.applying(to: input) == input)
        #expect(ChatIntent.plan.applying(to: input).text.hasSuffix(input.text))
        #expect(ChatIntent.ask.applying(to: input).text.contains("Do not edit files"))
        #expect(ChatIntent.plan.applying(to: UserInput(text: "/help")).text == "/help")
    }

    @Test @MainActor func liveWorkDistinguishesWaitingAndCompletion() {
        let session = SessionController(meta: SessionMeta(projectID: UUID(), agent: .codex)) { _ in throw CancellationError() }
        session.apply(.phaseChanged(.running))
        session.apply(.tool(ToolCall(id: "run", name: "lookup", kind: .mcp, title: "Get checks", detail: "")))
        #expect(session.progressLabel == "Waiting for lookup")
        #expect(session.lastProgressAt != nil)
        session.apply(.phaseChanged(.waitingForUser))
        #expect(session.progressLabel == "Waiting for you")
        session.apply(.phaseChanged(.idle))
        #expect(session.progressLabel == "Idle")
    }

    @Test @MainActor func watcherOnlyLinksToReportedGitHubRuns() {
        let session = SessionController(meta: SessionMeta(projectID: UUID(), agent: .codex)) { _ in throw CancellationError() }
        session.apply(.phaseChanged(.running))
        var call = ToolCall(id: "watch", name: "shell", kind: .shell, title: "Check CI", detail: "gh pr checks --watch")
        call.output = "https://github.com.invalid/app/demo/actions/runs/7"
        session.apply(.tool(call))
        #expect(session.progressLabel == "Waiting for GitHub Actions")
        #expect(session.activeRunURL == nil)
        session.apply(.toolOutput(id: call.id, delta: " See https://github.com/app/demo/actions/runs/72/job/13"))
        #expect(session.activeRunURL?.absoluteString == "https://github.com/app/demo/actions/runs/72")
        session.apply(.phaseChanged(.idle))
        #expect(session.activeRunURL == nil)
    }

    @Test func projectStartChoiceSurvivesRestart() throws {
        var project = Project(path: "/tmp/fixture")
        #expect(project.ticketStartMode == nil)
        project.ticketStartMode = .factory
        let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(restored.ticketStartMode == .factory)
    }

    @Test func importOnlyCreatesEditableRoutes() throws {
        let data = Data(#"{"openapi":"3.1.0","servers":[{"url":"https://example.org/api"}],"paths":{"/books/{id}":{"get":{"summary":"Read"},"delete":{},"parameters":[]},"//other.host":{"post":{}}}}"#.utf8)
        let routes = try OpenAPIRoutes.read(data)
        #expect(routes.map(\.method) == ["GET", "DELETE"])
        #expect(routes.first?.target == "https://example.org/api")
        #expect(routes.allSatisfy { $0.manualID != nil && $0.path == "/books/{id}" })
        let invalid = Data(#"{"openapi":"3.0.0","servers":[{"url":"https://user:secret@example.org"}],"paths":{"/":{"get":{}}}}"#.utf8)
        #expect(try OpenAPIRoutes.read(invalid).first?.target == "")
        #expect(throws: (any Error).self) { try OpenAPIRoutes.read(Data("{}".utf8)) }
    }
}
