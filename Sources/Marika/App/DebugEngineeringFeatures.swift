#if DEBUG
import AppKit
import MarikaCore

extension DebugDriver {
    static func engineeringFeatures(_ model: AppModel, phase: String) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil, let project = model.selectedProject else { throw DriverError("Use isolated engineering feature data") }
        if phase == "restore" {
            guard let run = model.project(id: project.id)?.workflowRuns?.first(where: { $0.name == "Interrupted fixture" }),
                  run.status == .interrupted, run.steps[0].status == .succeeded, run.steps[1].status == .interrupted else { throw DriverError("Interrupted workflow was not recovered safely") }
            log("Workflow restart recovery retained the completed step and requires explicit retry")
            return
        }
        if phase == "workflow" {
            let definition = AutomationWorkflow(name: "Fixture workflow", steps: [
                WorkflowStep(name: "Write first", kind: .command, instruction: "printf 'first\\n' >> workflow-result.txt"),
                WorkflowStep(name: "Review", kind: .approval, instruction: "Approve the second write"),
                WorkflowStep(name: "Write second", kind: .command, instruction: "printf 'second\\n' >> workflow-result.txt"),
                WorkflowStep(name: "Agent check", kind: .agent, instruction: "Check the fixture result")])
            try await model.saveWorkflow(definition, projectID: project.id)
            let id = try await model.startWorkflow(definition.id, projectID: project.id, key: "fixture-event")
            for _ in 0..<120 where model.workflowRun(id, projectID: project.id)?.status != .approval { try await pause(0.05) }
            guard let waiting = model.workflowRun(id, projectID: project.id), waiting.status == .approval,
                  let path = waiting.workspace?.workingPath else { throw DriverError("Workflow did not pause for approval") }
            let result = URL(fileURLWithPath: path).appendingPathComponent("workflow-result.txt")
            guard try String(contentsOf: result, encoding: .utf8) == "first\n",
                  !FileManager.default.fileExists(atPath: project.path + "/workflow-result.txt") else { throw DriverError("Workflow escaped isolation or ran past approval") }
            let duplicate = try await model.startWorkflow(definition.id, projectID: project.id, key: "fixture-event")
            guard duplicate == id else { throw DriverError("A retried event created another run") }
            try await model.resumeWorkflow(id, projectID: project.id, approve: true)
            for _ in 0..<180 where model.workflowRun(id, projectID: project.id)?.status != .completed { try await pause(0.05) }
            guard let completed = model.workflowRun(id, projectID: project.id), completed.status == .completed,
                  try String(contentsOf: result, encoding: .utf8) == "first\nsecond\n",
                  let agentID = completed.steps.last?.sessionID,
                  model.controllers[agentID]?.meta.agentTask?.workspace?.rootPath == completed.workspace?.rootPath else { throw DriverError("Workflow stages did not share a workspace or replayed a completed command") }
            var scheduled = AutomationWorkflow(name: "Scheduled fixture", steps: [WorkflowStep(name: "Scheduled command", kind: .command, instruction: "printf scheduled > scheduled.txt")])
            scheduled.cron = "0 * * * *"; scheduled.scheduleEnabled = true
            try await model.saveWorkflow(scheduled, projectID: project.id)
            model.updateProject(project.id) { value in
                if let index = value.workflows?.firstIndex(where: { $0.id == scheduled.id }) { value.workflows?[index].nextRun = .distantPast }
            }
            await model.runWorkflowSchedules(); await model.runWorkflowSchedules()
            for _ in 0..<120 where model.project(id: project.id)?.workflowRuns?.last(where: { $0.workflowID == scheduled.id })?.status != .completed { try await pause(0.05) }
            guard model.project(id: project.id)?.workflowRuns?.filter({ $0.workflowID == scheduled.id }).count == 1 else { throw DriverError("The schedule duplicated a run") }
            var hooked = AutomationWorkflow(name: "Webhook fixture", steps: [WorkflowStep(name: "Webhook command", kind: .command, instruction: "printf webhook > webhook.txt")])
            hooked.webhookEnabled = true
            model.updateProject(project.id) { $0.workflows = ($0.workflows ?? []) + [hooked] }
            let server = try BrowserBridgeServer(token: "fixture-token", path: "/workflows", responseStatus: { $0["error"] == nil ? 202 : 409 }) { request in await model.receiveWorkflowWebhook(request) }
            let endpoint = try await server.start()
            defer { server.stop() }
            var request = URLRequest(url: URL(string: endpoint)!)
            request.httpMethod = "POST"; request.setValue("Bearer fixture-token", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONValue.object(["projectID": .string(project.id.uuidString), "workflowID": .string(hooked.id.uuidString), "eventID": "event-1", "input": ["request": "Fixture"]]).serialized()
            let transport = URLSession(configuration: .ephemeral)
            defer { transport.invalidateAndCancel() }
            let (firstData, firstResponse) = try await transport.data(for: request)
            let (secondData, secondResponse) = try await transport.data(for: request)
            guard (firstResponse as? HTTPURLResponse)?.statusCode == 202, (secondResponse as? HTTPURLResponse)?.statusCode == 202,
                  try JSONValue(parsing: firstData)["runID"] == JSONValue(parsing: secondData)["runID"] else { throw DriverError("Webhook acceptance or event deduplication failed") }
            for _ in 0..<120 where model.project(id: project.id)?.workflowRuns?.last(where: { $0.workflowID == hooked.id })?.status != .completed { try await pause(0.05) }
            guard model.project(id: project.id)?.workflowRuns?.filter({ $0.workflowID == hooked.id }).count == 1 else { throw DriverError("Webhook replay duplicated work") }
            model.updateProject(project.id) { $0.workflows?.removeAll { $0.id == scheduled.id || $0.id == hooked.id } }
            var interrupted = WorkflowRun(workflow: definition, trigger: "Fixture", input: "")
            interrupted.name = "Interrupted fixture"; interrupted.status = .running
            interrupted.steps[0].status = .succeeded; interrupted.steps[0].output = "Already completed"
            interrupted.steps[1].status = .running
            model.updateProject(project.id) { $0.workflowRuns = ($0.workflowRuns ?? []) + [interrupted] }
            guard await model.save() else { throw DriverError("Workflow fixture did not save") }
            model.switchPanel(.workflows)
            log("Workflow isolation, approval, command and agent steps, schedule, live authenticated webhook deduplication and persistence passed")
            return
        }
        let image = NSImage(size: NSSize(width: 360, height: 740))
        image.lockFocus(); NSColor.windowBackgroundColor.setFill(); NSBezierPath(rect: NSRect(x: 0, y: 0, width: 360, height: 740)).fill()
        NSColor.systemBlue.setFill(); NSBezierPath(roundedRect: NSRect(x: 28, y: 230, width: 304, height: 120), xRadius: 16, yRadius: 16).fill()
        ("Device preview" as NSString).draw(at: NSPoint(x: 45, y: 600), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.labelColor]); image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else { throw DriverError("Could not make device fixture") }
        let service = DeviceService(environment: [:]) { tool, arguments in
            if tool == "xcrun" { return CommandResult(status: 0, stdout: Data(#"{"devices":{}}"#.utf8), stderr: Data(), timedOut: false) }
            let data = arguments.contains("screencap") ? png : Data("List of devices attached\nemulator-5554 device model:Pixel_8\n".utf8)
            return CommandResult(status: 0, stdout: data, stderr: Data(), timedOut: false)
        }
        let devices = DeviceWorkspace(environment: [:], service: service)
        model.runtimeTools(for: project.id).devices = devices
        await devices.refresh()
        guard let target = devices.inventory.devices.first else { throw DriverError("No fixture device") }
        model.selectDevice(target.id, project: project)
        let caller = try await current(model)
        let disabled = await model.performAgentTool(["name": "device_list"], callerID: caller.id, projectID: project.id)
        guard disabled["isError"]?.bool == true else { throw DriverError("Device access was enabled by default") }
        model.updateProject(project.id) { $0.deviceSettings?.agentAccess = true }
        let screenshot = await model.performAgentTool(["name": "device_screenshot", "arguments": ["id": .string(target.id)]], callerID: caller.id, projectID: project.id)
        guard screenshot["content"]?[1]?["type"]?.string == "image" else { throw DriverError("Shared device screenshot was not returned") }
        let other = await model.performAgentTool(["name": "device_action", "arguments": ["id": "Android:other", "action": "home"]], callerID: caller.id, projectID: project.id)
        guard other["isError"]?.bool == true else { throw DriverError("Agent operated an unshared device") }
        await devices.capture()
        let hostingService = GitHostingService(root: project.url, environment: [:]) { _, request, diff in
            if diff { return Data("--- a/login.swift\n+++ b/login.swift\n@@ -1 +1 @@\n-old\n+fixed\n".utf8) }
            let item: JSONValue = ["iid": 24, "title": "Fix sign-in recovery", "description": "Keep drafts when an account session expires.", "state": "opened", "author": ["username": "teammate"], "source_branch": "fix-sign-in", "target_branch": "main", "web_url": "https://gitlab.com/studio/app/-/merge_requests/24"]
            return try (request.method == "GET" ? JSONValue.array([item]) : item).serialized()
        }
        let hosting = GitHostingWorkspace(root: project.url, environment: [:], service: hostingService)
        hosting.remote = "https://gitlab.com/studio/app"; hosting.provider = .gitlab
        model.runtimeTools(for: project.id).hosting = hosting
        await hosting.refresh()
        guard hosting.items.count == 1 else { throw DriverError("Git hosting fixture failed") }
        log("Device permission boundaries, screenshot transport and Git hosting list passed")
        model.switchPanel(.devices)
    }
}
#endif
