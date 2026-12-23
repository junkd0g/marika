#if DEBUG
import Foundation
import MarikaCore

@MainActor enum DebugBrowserAccessChecks {
    static func run(_ model: AppModel) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil, let project = model.selectedProject else {
            throw BrowserError.message("Use an isolated browser-access fixture.")
        }
        let browser = model.browser(for: project)
        let page = browser.selectedPage!
        let external = URL(string: "https://accounts.google.com/")!
        guard !browser.agentAccessEnabled, !browser.agentAllowed(external) else {
            throw BrowserError.message("Agent access was enabled before consent.")
        }
        browser.agentAccessEnabled = true
        guard browser.agentAccessEnabled, browser.agentAllowed(external),
              browser.agentAllowed(URL(string: "https://other.example/redirect")!),
              !browser.agentAllowed(URL(string: "javascript:alert(1)")!),
              !browser.agentAllowed(URL(fileURLWithPath: "/etc/hosts")) else {
            throw BrowserError.message("Default access or browser address boundaries are incorrect.")
        }
        // Set metadata only; this check must never load an external service.
        page.url = external; page.title = "Fixture account page"
        let visible = await browser.performTool(["name": "browser_tabs"])
        guard visible["content"]?[0]?["text"]?.string?.contains("Fixture account page") == true else {
            throw BrowserError.message("Default access hid an external tab.")
        }
        let first = UUID(), second = UUID()
        let local = project.url.appendingPathComponent("index.html").absoluteString
        let open: JSONValue = ["name": "browser_open_agent_tab", "arguments": ["url": .string(local)]]
        let evidenceHandler = browser.onAgentEvidence
        defer { browser.onAgentEvidence = evidenceHandler }
        var captured = false
        browser.onAgentEvidence = { session, action, url, image in
            captured = session == first && action == "browser_open_agent_tab" && url == local
                && image.starts(with: [137, 80, 78, 71])
        }
        let configuration = try await browser.agentConfiguration(executable: URL(fileURLWithPath: "/usr/bin/false"), sessionID: first)
        var request = URLRequest(url: URL(string: configuration.endpoint)!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
        request.httpBody = try open.serialized()
        request.timeoutInterval = 25
        let (payload, _) = try await URLSession.shared.data(for: request)
        let one = try JSONValue(parsing: payload)
        let two = await browser.performTool(open, sessionID: second)
        guard one["isError"]?.bool != true, two["isError"]?.bool != true,
              browser.selectedPageID == page.id,
              let owned = browser.agentTabs.first(where: { $0.value.sessionID == first })?.key else {
            throw BrowserError.message("Agent tabs were not isolated from the selected human tab.")
        }
        guard captured else { throw BrowserError.message("The bridge did not record a screenshot from the background agent tab.") }
        let unauthorized = await browser.performTool(["name": "browser_select_tab", "arguments": ["id": .string(owned.uuidString)]], sessionID: second)
        browser.setAgentPaused(true, pageID: owned)
        let paused = await browser.performTool(["name": "browser_snapshot"], sessionID: first)
        browser.setAgentPaused(false, pageID: owned)
        let resumed = await browser.performTool(["name": "browser_snapshot"], sessionID: first)
        guard unauthorized["isError"]?.bool == true, paused["isError"]?.bool == true, resumed["isError"]?.bool != true else {
            throw BrowserError.message("Browser ownership or takeover was not enforced.")
        }
        browser.closeAgentConnection(first)
        browser.closeAgentConnection(second)
        for agentPage in browser.pages.filter({ $0.id != page.id }) { browser.close(agentPage, remember: false) }
        browser.agentAccessEnabled = false
        let hidden = await browser.performTool(["name": "browser_tabs"])
        let blocked = await browser.performTool(["name": "browser_snapshot"])
        guard hidden["content"]?[0]?["text"]?.string?.contains("Fixture account page") == false,
              blocked["isError"]?.bool == true, !browser.canUseAgent else {
            throw BrowserError.message("Explicitly turning access off did not block the bridge.")
        }
        // Also exercise restore when no browser tabs have been saved yet.
        let restored = BrowserWorkspace(root: project.url)
        defer { restored.stop() }
        var empty = ProjectLayout(); empty.browserAgentAccessEnabled = false
        restored.restore(empty)
        guard !restored.agentAccessEnabled else { throw BrowserError.message("Empty-tab restore reset the access choice.") }

        page.load(project.url.appendingPathComponent("index.html"))
        model.openProject(project, tab: .browser)
        guard await model.save(), let saved = try await model.store.loadWorkspace().projects.first(where: { $0.id == project.id }),
              saved.layout?.browserAgentAccessEnabled == false else {
            throw BrowserError.message("The app did not save the browser-access choice.")
        }
    }

    static func toolAgent(_ model: AppModel) async throws {
        guard DebugFixtureSettings.value("MARIKA_DATA") != nil, let project = model.selectedProject else {
            throw BrowserError.message("Use an isolated Browser Agent fixture.")
        }
        let browser = model.browser(for: project)
        try await DebugToolAgentChecks.finished { browser.selectedPage?.isLoading == false }
        guard let source = browser.toolAgentSource, let sourcePage = browser.selectedPage else {
            throw BrowserError.message("Browser Agent has no selected page.")
        }
        let count = model.workspace.sessions.count
        let blocked = try? await model.startToolAgent(.browser(source), project: project, prompt: "Read this page.")
        try DebugToolAgentChecks.require(blocked == nil && model.workspace.sessions.count == count, "An agent launched without Browser sharing")
        browser.agentAccessEnabled = true
        defer { browser.agentAccessEnabled = false }
        let session = try await model.startToolAgent(.browser(source), project: project, prompt: "Read this page and inspect the layout.")
        defer { session.interrupt(); browser.closeAgentConnection(session.id) }
        let bridge = try await browser.agentConfiguration(executable: URL(fileURLWithPath: "/usr/bin/false"),
                                                          sessionID: session.id, toolKind: .browser)
        func call(_ name: String, _ parameters: JSONValue = [:]) async throws -> JSONValue {
            var request = URLRequest(url: URL(string: bridge.endpoint)!)
            request.httpMethod = "POST"
            request.setValue("Bearer " + bridge.token, forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONValue.object(["name": .string(name), "arguments": parameters]).serialized()
            request.timeoutInterval = 20
            let (data, _) = try await URLSession.shared.data(for: request)
            return try JSONValue(parsing: data)
        }
        let other = browser.newPage(url: project.url.appendingPathComponent("other.html"))
        defer { browser.close(other, remember: false) }
        try await DebugToolAgentChecks.finished { !other.isLoading }
        let initial = try await call("tool_context")
        let text = initial["content"]?[0]?["text"]?.string ?? ""
        try DebugToolAgentChecks.require(initial["isError"]?.bool == false && text.contains("Browser access fixture") &&
                                         !text.contains("Unrelated browser page"), "Tool context followed the user to another tab")
        let tabs = try await call("browser_tabs")
        try DebugToolAgentChecks.require(tabs["content"]?[0]?["text"]?.string?.contains(other.id.uuidString) == false,
                                         "Browser Agent listed another manual tab")
        let forbidden = try await call("browser_select_tab", ["id": .string(other.id.uuidString)])
        try DebugToolAgentChecks.require(forbidden["isError"]?.bool == true, "Browser Agent selected another manual tab")
        let scrollManual = try await call("browser_scroll", ["pixels": 100])
        try DebugToolAgentChecks.require(scrollManual["isError"]?.bool == true, "Browser Agent changed a manual tab")
        let opened = try await call("browser_open_agent_tab", ["url": .string(source.url.absoluteString)])
        guard opened["isError"]?.bool == false, let owned = browser.ownedPage(for: session.id) else {
            throw BrowserError.message("Browser Agent did not open its own tab.")
        }
        defer { browser.close(owned, remember: false) }
        let scrolled = try await call("browser_scroll", ["pixels": 100])
        try DebugToolAgentChecks.require(scrolled["isError"]?.bool == false && browser.selectedPage === other,
                                         "Agent tab actions changed the active manual tab")
        browser.setAgentPaused(true, pageID: owned.id)
        let paused = try await call("browser_snapshot")
        try DebugToolAgentChecks.require(paused["isError"]?.bool == true, "Takeover did not pause Browser Agent access")
        browser.setAgentPaused(false, pageID: owned.id)
        browser.agentAccessEnabled = false
        let disabled = try await call("browser_snapshot")
        try DebugToolAgentChecks.require(disabled["isError"]?.bool == true, "Turning sharing off did not block Browser Agent")
        browser.agentAccessEnabled = true
        browser.close(owned, remember: false)
        sourcePage.load(other.url!)
        try await DebugToolAgentChecks.finished { !sourcePage.isLoading }
        let changed = try await call("tool_context")
        try DebugToolAgentChecks.require(changed["isError"]?.bool == true, "Browser Agent read a replacement page in its source tab")
        sourcePage.load(source.url)
    }

    static func restored(_ model: AppModel) throws {
        guard let project = model.selectedProject, model.projectTabs[project.id] == .browser,
              model.projectRuntimeTools[project.id]?.browser?.agentAccessEnabled == false else {
            throw BrowserError.message("Browser access did not survive an app restart.")
        }
    }
}
#endif
