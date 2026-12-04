#if DEBUG
import Foundation
import MarikaCore

extension DebugDriver {
    static func pocketCheck(_ model: AppModel, step: JSONValue) async throws {
        guard let project = model.selectedProject, let session = model.selectedSession else { throw DriverError("Open a Pocket fixture") }
        if step["phase"]?.string == "relay" {
            model.setPreferences { var settings = PocketSettings(); settings.enabled = true; settings.connectionMode = .internet; settings.projectIDs = [project.id]; $0.pocket = settings }
            model.pocket.relayTestLoopback = true
            await model.pocket.configureRelay(url: "ws://127.0.0.1:8787", accessKey: "fixture-relay-key-for-local-tests-only-12345", model: model)
            guard let pairing = model.pocket.pairing, let temporary = pairing.relay else { throw DriverError(model.pocket.error ?? "No relay pairing") }
            try await pause(1)
            let initial = try PocketRelayClient(configuration: temporary, allowTestLoopback: true)
            var pair = PocketRequest("pair"); pair.code = pairing.code; pair.deviceName = "Relay fixture"
            let paired = try await initial.call(pair)
            guard let privateRelay = paired.relay, let token = paired.token, privateRelay.roomID != temporary.roomID,
                  privateRelay.encryptionKey != temporary.encryptionKey else { throw DriverError("Pairing did not upgrade to a private channel") }
            await initial.close(); try await pause(1)
            let client = try PocketRelayClient(configuration: privateRelay, allowTestLoopback: true)
            var request = PocketRequest("send"); request.token = token; request.sessionID = session.id; request.text = "Encrypted relay hello"; request.requestID = UUID()
            let sent = try await client.call(request)
            guard sent.error == nil else { throw DriverError(sent.error ?? "Relay send failed") }
            for _ in 0..<100 where model.controllers[session.id]?.isBusy == true { try await pause(0.05) }
            request.operation = "conversation"
            guard try await client.call(request).conversation?.messages.contains(where: { $0.text.contains("Encrypted relay hello") && $0.role == "assistant" }) == true else { throw DriverError("Relay response missing") }
            guard let controller = model.controllers[session.id] else { throw DriverError("Missing live controller") }
            controller.apply(.phaseChanged(.running))
            let before = try await client.call(request).conversation!
            var watch = PocketRequest("watch"); watch.token = token; watch.sessionID = session.id; watch.revision = before.revision
            let watching = Task { [watch] in try await client.call(watch) }
            try await pause(0.1)
            controller.apply(.textDelta(id: "pocket-live-fixture", delta: "A partial reply", parentToolID: nil))
            controller.flushDeltas()
            let firstUpdate = try await watching.value.update
            guard let firstUpdate, let partial = firstUpdate.applying(to: before),
                  partial.messages.last?.text == "A partial reply", partial.chat.phase == "running", firstUpdate.messages.count == 1 else {
                throw DriverError("Partial reply did not stream before completion")
            }
            watch.revision = partial.revision
            let finishing = Task { [watch] in try await client.call(watch) }
            try await pause(0.1)
            controller.apply(.textFinished(id: "pocket-live-fixture", text: "A partial reply, now complete.", parentToolID: nil))
            controller.apply(.phaseChanged(.idle))
            let completed = try await finishing.value.update?.applying(to: partial)
            guard completed?.messages.last?.text == "A partial reply, now complete.", completed?.chat.phase == "idle" else {
                throw DriverError("Final live reply did not replace partial text")
            }
            log("Live encrypted updates delivered partial text before completion and reconciled the final reply")
            model.pocket.revoke(model: model); try await pause(1)
            do { _ = try await client.call(request); throw DriverError("Revoked relay credentials still worked") }
            catch is DriverError { throw DriverError("Revoked relay credentials still worked") }
            catch {}
            await client.close()
            await model.pocket.pair(model: model)
            if let path = step["path"]?.string, let link = try model.pocket.pairing?.link() {
                try Data(link.absoluteString.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
            log("Remote relay pairing upgrades keys; message round-trip and revocation passed")
            return
        }
        if step["phase"]?.string == "paired" {
            guard model.pocket.deviceName != nil, model.pocket.lastSeen != nil else { throw DriverError("The iPhone did not pair") }
            log("iPhone paired over certificate-pinned TLS")
            return
        }
        if let host = step["host"]?.string { model.pocket.host = host }
        model.setPreferences { var settings = PocketSettings(); settings.enabled = true; settings.connectionMode = .local; settings.projectIDs = [project.id]; $0.pocket = settings }
        await model.pocket.start(model: model)
        guard model.pocket.endpoint != nil else { throw DriverError(model.pocket.error ?? "Pocket listener unavailable") }
        await model.pocket.pair(model: model)
        guard let pairing = model.pocket.pairing else { throw DriverError("Pairing did not start") }
        let rejected = await model.pocket.handle(PocketRequest("snapshot"), model: model)
        guard rejected.error != nil else { throw DriverError("Unauthenticated Pocket access succeeded") }
        var pair = PocketRequest("pair"); pair.code = pairing.code; pair.deviceName = "Protocol fixture"
        let response = await model.pocket.handle(pair, model: model)
        guard let token = response.token else { throw DriverError(response.error ?? "Pairing failed") }
        var denied = PocketRequest("conversation"); denied.token = token; denied.sessionID = UUID()
        guard await model.pocket.handle(denied, model: model).error != nil else { throw DriverError("Unshared conversation was readable") }
        var send = PocketRequest("send"); send.token = token; send.sessionID = session.id; send.text = "Pocket connection test"; send.requestID = UUID()
        let sent = await model.pocket.handle(send, model: model)
        guard sent.error == nil else { throw DriverError(sent.error ?? "Send failed") }
        let duplicate = await model.pocket.handle(send, model: model)
        guard duplicate.error == nil, model.controllers[session.id]?.items.filter({ if case .user(let text, _) = $0.content { return text == "Pocket connection test" }; return false }).count == 1 else { throw DriverError("Pocket duplicated a message") }
        for _ in 0..<100 where model.controllers[session.id]?.isBusy == true { try await pause(0.05) }
        var conversation = PocketRequest("conversation"); conversation.token = token; conversation.sessionID = session.id
        guard await model.pocket.handle(conversation, model: model).conversation?.messages.contains(where: { $0.role == "assistant" }) == true else { throw DriverError("Agent reply did not reach Pocket") }
        guard let controller = model.controllers[session.id] else { throw DriverError("Missing Pocket conversation") }
        let plan = ProjectArtifact(sessionID: session.id, title: "Fixture plan", kind: .plan, body: "Run the check.")
        model.saveArtifact(plan, projectID: project.id)
        var review = PocketRequest("review"); review.token = token; review.sessionID = UUID()
        guard await model.pocket.handle(review, model: model).error != nil else { throw DriverError("Unshared Pocket review was readable") }
        review.sessionID = session.id
        guard await model.pocket.handle(review, model: model).review?.plans.contains(where: { $0.id == plan.id && $0.body == plan.body }) == true else {
            throw DriverError("Shared plan was missing from Pocket review")
        }
        let approval = ApprovalRequest(id: "pocket-plan", kind: .plan(plan.body), title: plan.title)
        controller.apply(.approvalRequested(approval))
        guard await model.pocket.handle(conversation, model: model).conversation?.approval?.plan == plan.body else {
            throw DriverError("Pending plan was missing from Pocket")
        }
        var responseRequest = PocketRequest("approval")
        responseRequest.token = token; responseRequest.sessionID = session.id; responseRequest.approvalID = approval.id
        responseRequest.decision = "plan"; responseRequest.text = "A stale plan"
        guard await model.pocket.handle(responseRequest, model: model).error != nil, controller.pendingApproval?.id == approval.id else {
            throw DriverError("Pocket approved a stale plan")
        }
        responseRequest.text = plan.body
        guard await model.pocket.handle(responseRequest, model: model).error == nil, controller.pendingApproval == nil else {
            throw DriverError("Pocket could not approve the reviewed plan")
        }
        let question = AgentQuestion(id: "scope", header: "Scope", question: "Which scope?",
                                     options: [.init(label: "Current file", value: "file")], allowsFreeText: false)
        let questions = ApprovalRequest(id: "pocket-questions", kind: .questions([question]), title: "Questions")
        controller.apply(.approvalRequested(questions))
        guard await model.pocket.handle(conversation, model: model).conversation?.approval?.questions?.first?.options.first?.answer == "file" else {
            throw DriverError("Pocket lost the question or its choice")
        }
        responseRequest.approvalID = questions.id; responseRequest.decision = "answers"; responseRequest.answers = ["scope": ["invalid"]]
        guard await model.pocket.handle(responseRequest, model: model).error != nil, controller.pendingApproval?.id == questions.id else {
            throw DriverError("Pocket accepted an invalid choice")
        }
        responseRequest.answers = ["scope": ["file"]]
        guard await model.pocket.handle(responseRequest, model: model).error == nil, controller.pendingApproval == nil else {
            throw DriverError("Pocket could not answer the current question")
        }
        log("Pocket review scope, stale plan rejection, plan approval and structured answers passed")
        let definition = AutomationWorkflow(name: "Pocket workflow fixture", steps: [
            WorkflowStep(name: "Approve evidence", kind: .approval, instruction: "Review the saved evidence.")
        ])
        var run = WorkflowRun(workflow: definition, trigger: "Fixture", input: "")
        run.status = .approval
        run.steps[0].status = .approval
        model.updateProject(project.id) { $0.workflowRuns = ($0.workflowRuns ?? []) + [run] }
        var runRequest = PocketRequest("workflow"); runRequest.token = token; runRequest.workflowRunID = run.id; runRequest.projectID = UUID()
        guard await model.pocket.handle(runRequest, model: model).error != nil else { throw DriverError("Pocket exposed the run outside the project") }
        runRequest.projectID = project.id
        guard let waiting = await model.pocket.handle(runRequest, model: model).workflow,
              waiting.workflow.status == .approval, waiting.steps.first?.output == "Review the saved evidence." else {
            throw DriverError("Workflow approval was not readable in Pocket")
        }
        runRequest.operation = "workflowAction"; runRequest.decision = "approve"; runRequest.revision = "stale"
        guard await model.pocket.handle(runRequest, model: model).error != nil else { throw DriverError("Pocket accepted a stale workflow decision") }
        runRequest.revision = waiting.workflow.revision
        guard await model.pocket.handle(runRequest, model: model).workflow?.workflow.status == .completed else {
            throw DriverError("Pocket did not apply the reviewed workflow approval")
        }
        log("Pocket workflow authorization, evidence, stale decision rejection and approval passed")
        model.pocket.revoke()
        guard await model.pocket.handle(conversation, model: model).error != nil else { throw DriverError("Revoked phone still had access") }
        await model.pocket.pair(model: model)
        guard let link = try model.pocket.pairing?.link(), let path = step["path"]?.string else { throw DriverError("Provide a pairing output file") }
        try Data(link.absoluteString.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        log("Pocket auth, project scope, chat send/reply, deduplication and revocation passed; waiting for iPhone")
    }
}
#endif
