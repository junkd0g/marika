#if DEBUG
import Foundation
import MarikaCore

@MainActor
enum DebugToolRoutingChecks {
    static func run(_ model: AppModel) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil,
              let caller = model.selectedSession, let project = model.project(for: caller),
              let other = model.spaceProjects.first(where: { $0.id != project.id }) else {
            throw DesignToolError("Tool routing checks require two isolated fixture projects.")
        }
        let fixture = Fixture(model: model, caller: caller, project: project)
        try await fixture.authorization(other: other)
        try await fixture.codeReviewProposal()
        try await fixture.codeReviewSnapshot()
        try await fixture.knowledge()
        try await fixture.pinnedContext(other: other)
        try await fixture.publishers()
        try await fixture.childAgents()
    }

    @MainActor private struct Fixture {
        let model: AppModel
        let caller: SessionMeta
        let project: Project

        func call(_ name: String, _ arguments: JSONValue = [:]) async -> JSONValue {
            await model.performAgentTool(["name": .string(name), "arguments": arguments], callerID: caller.id, projectID: project.id)
        }

        func success(_ name: String, _ arguments: JSONValue = [:]) async throws -> String {
            let result = await call(name, arguments)
            let text = result["content"]?[0]?["text"]?.string ?? ""
            try expect(result["isError"]?.bool != true, "\(name): \(text)")
            return text
        }

        func expect(_ condition: Bool, _ message: String) throws {
            if !condition { throw DesignToolError("Tool routing: " + message) }
        }

        func authorization(other: Project) async throws {
            let crossProject = await model.performAgentTool(["name": "project_publish_api"], callerID: caller.id, projectID: other.id)
            try expect(crossProject["isError"]?.bool == true && model.project(id: other.id)?.apiCollection == nil, "cross-project write was allowed")
            let missingCaller = await model.performAgentTool(["name": "project_get_design"], callerID: UUID(), projectID: project.id)
            try expect(missingCaller["isError"]?.bool == true, "missing caller was allowed")
            for (name, message) in [("unknown_tool", "Unknown agent tool."), ("project_publish_comparison", "assigned comparison ID"),
                                    ("project_publish_research", "assigned Research run ID"), ("project_publish_scan_review", "your own scan ID")] {
                let result = await call(name)
                try expect(result["isError"]?.bool == true && result["content"]?[0]?["text"]?.string?.contains(message) == true, "wrong rejection for \(name)")
            }
        }

        func codeReviewSnapshot() async throws {
            let request: JSONValue = ["name": "project_get_code_review", "arguments": ["page": 1]]
            let patch = "diff --git a/file b/file\n--- a/file\n+++ b/file\n@@ -0,0 +1 @@\n+fixture\n"
            let snapshot = try CodeReviewSnapshot(patch: patch)
            let run = try CodeReviewRun(source: .workingChanges, target: "Fixture", repositoryPath: project.path, snapshot: snapshot,
                                        instructions: "", rules: [], reviewers: [CodeReviewReviewer(provider: caller.agent)])
            let id = run.assignments[0].id
            var reviewer = SessionMeta(id: id, projectID: project.id, agent: caller.agent, agentTask: AgentTask(prompt: "Review"))
            reviewer.agentTask?.codeReviewRunID = run.id
            try await model.store.saveCodeReviewSnapshot(snapshot, id: run.id, projectID: project.id)
            model.updateProject(project.id) { $0.codeReviewRuns = [run] }
            model.editSpaceContent { $0.sessions.append(reviewer) }

            let unauthorized = await model.performAgentTool(request, callerID: caller.id, projectID: project.id)
            try expect(unauthorized["isError"]?.bool == true, "another chat could read the review snapshot")
            let response = await model.performAgentTool(request, callerID: id, projectID: project.id)
            let body = response["content"]?[0]?["text"]?.string ?? ""
            try expect(try JSONValue(parsing: Data(body.utf8))["patch"]?.string == patch, "the reviewer failed to read its exact patch")
            let write = await model.performAgentTool(["name": "project_create_ticket", "arguments": ["title": "Fixture"]],
                                                     callerID: id, projectID: project.id)
            try expect(write["isError"]?.bool == true, "a review chat could create a ticket")

            let finding: JSONValue = [
                "title": "Handle a failed result", "severity": "high", "path": "file", "line": 1, "side": "after",
                "evidence": "fixture", "impact": "A failed operation can be displayed as successful.",
                "action": "Keep failure and success in separate result states."
            ]
            let report: JSONValue = ["name": "project_publish_code_review", "arguments": [
                "report": ["summary": "Reviewed the new result handling.", "findings": [finding]]
            ]]
            let denied = await model.performAgentTool(report, callerID: caller.id, projectID: project.id)
            try expect(denied["isError"]?.bool == true, "another chat could publish a review report")
            let published = await model.performAgentTool(report, callerID: id, projectID: project.id)
            try expect(published["isError"]?.bool != true, "the reviewer could not publish findings")
            let current = model.project(id: project.id)?.codeReviewRuns?.first(where: { $0.id == run.id })
            try expect(current?.assignments.first?.report?.findings.first?.title == "Handle a failed result",
                       "the report was not saved to the assigned reviewer")
        }

        func codeReviewProposal() async throws {
            let context = try await success("project_get_code_review_setup")
            try expect(try JSONValue(parsing: Data(context.utf8))["repository"]?.string == project.url.lastPathComponent,
                       "the review setup missed the caller's repository")
            let invalid = await call("project_propose_code_review", ["draft": ["title": "Unknown rule", "projectRuleIDs": [.string(UUID().uuidString)]]])
            try expect(invalid["isError"]?.bool == true, "the draft accepted an unknown rule")
            let original = try await success("project_propose_code_review", ["draft": ["title": "First draft"]])
            let revised = try await success("project_propose_code_review", ["draft": [
                "title": "Review reliability", "source": "Working changes", "instructions": "Check the changed failure paths.",
                "reviewers": [["provider": .string(caller.agent.rawValue), "focus": "Error handling"]],
                "rules": [["name": "Retry failures", "instructions": "Check the retry path.", "saveToProject": true]]
            ]])
            let draftID = try JSONValue(parsing: Data(revised.utf8))["id"]?.string
            guard let current = model.project(id: project.id), let draft = current.codeReviewDrafts?.first else {
                throw DesignToolError("Missing review proposal")
            }
            try expect(original != revised && current.codeReviewDrafts?.count == 1 && draft.id.uuidString == draftID,
                       "a follow-up did not replace the chat's earlier draft")
            try expect(draft.rules.first?.saveToProject == true && current.codeReviewRules == nil && current.codeReviewRuns == nil,
                       "the proposal saved a project rule or started a review without approval")
        }

        func pinnedContext(other: Project) async throws {
            try model.pinFile("README.md", root: other.url, projectID: other.id)
            try model.pinFile("README.md", root: other.url, projectID: other.id)
            let listed = try await success("space_pinned_context")
            let files = try JSONValue(parsing: Data(listed.utf8))["files"]?.array ?? []
            guard files.count == 1, let id = files.first?["id"]?.string,
                  let pin = model.selectedSpace.pinnedFiles.first else { throw DesignToolError("Missing pinned context") }
            let args: JSONValue = ["id": .string(id)]
            let updated = "# Updated pinned file"
            try Data(updated.utf8).write(to: other.url.appendingPathComponent("README.md"))
            let read = try await success("space_pinned_context", args)
            try expect(try JSONValue(parsing: Data(read.utf8))["content"]?.string == updated, "pin did not return current file contents")
            try await model.usePinnedFileInChat(pin)
            try expect(model.controllers[caller.id]?.draftFiles.contains(where: { $0.text == updated }) == true,
                       "pin was not added to the chat draft")
            let destination = ProjectSpace(name: "Other Space")
            model.editSpaceContent { workspace in
                workspace.spaces.append(destination)
                _ = workspace.moveProject(other.id, to: destination.id)
            }
            let removed = await call("space_pinned_context", args)
            try expect(removed["isError"]?.bool == true, "a pin moved out of the Space was still readable")
        }

        func knowledge() async throws {
            _ = try await success("project_propose_knowledge", ["proposal": #"{"entry":{"title":"Routing decision","kind":"decision","content":"Keep the needle decision"},"reason":"Fixture proposal"}"#])
            var knowledge = model.project(id: project.id)?.knowledge ?? ProjectKnowledge()
            try expect(knowledge.entries.isEmpty && knowledge.proposals.count == 1, "proposal bypassed review")
            guard let proposal = knowledge.proposals.first else { throw DesignToolError("Missing fixture proposal") }
            try knowledge.approve(proposal.id)
            model.updateProject(project.id) { $0.knowledge = knowledge }
            guard let entry = knowledge.entries.first else { throw DesignToolError("Missing approved fixture entry") }
            let read = try await success("project_read_knowledge", ["id": .string(entry.id.uuidString), "revision": .int(1)])
            let search = try await success("project_search_knowledge", ["query": "needle"])
            try expect(read.contains("Keep the needle decision") && search.contains(entry.id.uuidString), "knowledge read/search lost the approved revision")
        }

        func publishers() async throws {
            for path in ["/first", "/second"] {
                let collection: JSONValue = ["baseURL": "http://127.0.0.1:3000", "endpoints": [["name": .string(path), "method": "GET", "path": .string(path), "source": "README.md"]]]
                _ = try await success("project_publish_api", ["collection": .string(String(decoding: try collection.serialized(), as: UTF8.self))])
            }
            try expect(model.project(id: project.id)?.apiCollection?.endpoints.map(\.path) == ["/first", "/second"], "same-publisher API merge lost a request")
            _ = try await success("project_publish_artifact", ["kind": "Plan", "title": "Fixture plan", "body": "Review routing behavior."])
            _ = try await success("project_publish_deliverable", ["deliverable": #"{"kind":"report","title":"Fixture report","body":"Routing evidence"}"#])
            try expect(model.project(id: project.id)?.artifacts?.count == 2, "artifact or deliverable was not stored")
            _ = try await success("project_scan_stats")
            guard let scan = model.project(id: project.id)?.scans?.last else { throw DesignToolError("Missing fixture scan") }
            _ = try await success("project_publish_scan_review", ["scanID": .string(scan.id.uuidString), "review": #"{"summary":"Reviewed fixture","inspectedFiles":["README.md"],"findings":[]}"#])
            try expect(model.project(id: project.id)?.scans?.last?.review?.summary == "Reviewed fixture", "scan review was not stored")
        }

        func childAgents() async throws {
            let list = try await success("agent_list")
            try expect(try JSONValue(parsing: Data(list.utf8)).array?.isEmpty == true, "unexpected child agent")
            for (name, args, message) in [("agent_spawn", JSONValue.object(["agent": "invalid"]), "Choose claude or codex."),
                                          ("agent_wait", JSONValue.object(["ids": []]), "one to four child agent IDs"),
                                          ("agent_status", JSONValue.object(["id": .string(caller.id.uuidString)]), "only access child agents"),
                                          ("agent_send", JSONValue.object(["id": .string(caller.id.uuidString)]), "only access child agents"),
                                          ("agent_stop", JSONValue.object(["id": .string(caller.id.uuidString)]), "only access child agents")] {
                let result = await call(name, args)
                try expect(result["isError"]?.bool == true && result["content"]?[0]?["text"]?.string?.contains(message) == true, "wrong child-agent rejection for \(name)")
            }
        }
    }
}
#endif
