#if DEBUG
import AppKit
import MarikaCore

extension DebugDriver {
    static func testSidebarShortcutDrag(_ step: JSONValue, model: AppModel) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil,
              let window = window(), let root = window.contentView,
              let from = step["from"]?.string.flatMap(SpaceSidebarShortcut.init(rawValue:)),
              let to = step["to"]?.string.flatMap(SpaceSidebarShortcut.init(rawValue:)),
              let start = marker(in: root, named: "space-shortcut-" + from.rawValue),
              let end = marker(in: root, named: "space-shortcut-" + to.rawValue) else {
            throw DriverError("Sidebar drag test requires two visible shortcuts")
        }
        window.makeKeyAndOrderFront(nil)
        let first = start.convert(NSPoint(x: start.bounds.midX, y: start.bounds.midY), to: nil)
        let last = end.convert(NSPoint(x: end.bounds.midX, y: end.bounds.midY), to: nil)
        func send(_ type: NSEvent.EventType, point: CGPoint) throws {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw DriverError("Could not create sidebar mouse event")
            }
            window.sendEvent(event)
        }
        var expected = model.selectedSpace
        expected.moveSidebarShortcut(from, to: to)
        try send(.leftMouseDown, point: first)
        for step in 1...12 {
            let fraction = CGFloat(step) / 12
            try send(.leftMouseDragged, point: CGPoint(x: first.x, y: first.y + (last.y - first.y) * fraction))
        }
        try send(.leftMouseUp, point: last)
        try await pause(0.5)
        guard model.selectedSpace.sidebarShortcuts == expected.sidebarShortcuts else { throw DriverError("Sidebar drag did not reorder shortcuts") }
    }

    static func testAgentTicket(_ model: AppModel) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil,
              let caller = model.selectedSession, let project = model.project(for: caller),
              let spaceID = project.spaceID, let other = model.workspace.spaces.first(where: { $0.id != spaceID }) else {
            throw DriverError("Ticket fixture needs a selected project and a second space")
        }
        let args: JSONValue = ["title": "Keep users signed in", "body": "## Expected\nA refresh keeps the user signed in.",
                               "kind": "Bug", "priority": "High"]
        let request: JSONValue = ["name": "project_create_ticket", "arguments": args]
        let browser = model.browser(for: project)
        await model.open(caller.id)
        guard let chat = model.controllers[caller.id] else { throw DriverError("Ticket fixture could not open chat") }
        let withoutRequest = try await browserMCPCall(request, browser: browser, sessionID: caller.id)
        guard withoutRequest["isError"]?.bool == true else { throw DriverError("Ticket created without a conversation turn") }
        chat.send(UserInput(text: "Create a high priority bug for losing login on refresh."))
        chat.draft = "Keep this unfinished follow-up."
        model.selectSpace(other.id)

        async let first = browserMCPCall(request, browser: browser, sessionID: caller.id)
        async let retry = browserMCPCall(request, browser: browser, sessionID: caller.id)
        let replies = try await [first, retry]
        guard replies.allSatisfy({ $0["isError"]?.bool != true }),
              let saved = model.workspace.spaces.first(where: { $0.id == spaceID })?.tickets,
              saved.count == 1, let ticket = saved.first,
              replies.allSatisfy({ $0["content"]?[0]?["text"]?.string?.contains(ticket.key) == true }),
              ticket.projectID == project.id, ticket.agentSource?.sessionID == caller.id,
              ticket.kind == .bug, ticket.priority == .high, ticket.status == .todo,
              model.selectedSpace.id == other.id, model.selectedSpace.tickets.isEmpty,
              chat.draft == "Keep this unfinished follow-up." else {
            throw DriverError("AI ticket was lost, duplicated, or created outside the caller's project")
        }
        let disk = try await model.store.loadWorkspace()
        guard disk.spaces.first(where: { $0.id == spaceID })?.tickets.first?.id == ticket.id else {
            throw DriverError("AI tool returned before saving the ticket")
        }
        model.openAgentChat(caller.id)
        if let source = ticket.agentSource {
            model.chatHistoryFocus = ChatHistoryFocus(sessionID: source.sessionID, itemID: source.messageID)
        }
        try await pause(0.4)
        try await run(["op": "clickMarker", "name": .string("chat-created-ticket-" + ticket.id.uuidString), "scroll": true], model)
        guard model.selectedSpace.id == spaceID, model.selectedSpace.section == .tickets,
              model.spaceTicketSelections[spaceID] == ticket.id else {
            throw DriverError("Chat link did not open the saved ticket (section: \(model.selectedSpace.section.rawValue))")
        }
        log("Agent ticket passed through MCP: scoping, saving, concurrent retries, and opening from chat")
    }
}
#endif
