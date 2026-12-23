import AppKit
import MarikaCore
import SwiftUI
import WebKit

struct ProjectBrowserView: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: BrowserWorkspace
    let project: Project
    var isVisible: Bool
    @State private var detectedPreview: PreviewConfiguration?
    @State private var hoveredTab: UUID?
    @State private var showsPreviewLogs = false
    @State private var showsToolAgent = false
    @State private var dragStart: CGFloat?

    private func chooseAgentAccess() {
        if browser.agentAccessEnabled { browser.agentAccessEnabled = false; return }
        let alert = NSAlert()
        alert.messageText = "Share this project’s browser with AI agents?"
        alert.informativeText = "Browser tools can share page text, addresses, and screenshots with your chosen AI provider, including content from signed-in pages in this project. Agents can also interact with sites in their own tabs. Your choice is saved for this project. You can turn sharing off at any time."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow sharing")
        if alert.runModal() == .alertSecondButtonReturn { browser.agentAccessEnabled = true }
    }

    private func attachScreenshot() {
        if browser.agentAccessEnabled { Task { await browser.attachFeedback() }; return }
        let alert = NSAlert()
        alert.messageText = "Add this page to your chat draft?"
        alert.informativeText = "The screenshot, page address and selected text will be shared with the provider you choose (OpenAI or Anthropic) when you send the message."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Add to draft")
        if alert.runModal() == .alertSecondButtonReturn { Task { await browser.attachFeedback() } }
    }

    var body: some View {
        let target = browser.toolAgentSource.map { ToolAgentTarget.browser($0) }
        let enableSharing: (() -> Void)? = browser.agentAccessEnabled ? nil : { chooseAgentAccess() }
        return ToolAgentLayout(project: project, kind: .browser, target: target, isOpen: showsToolAgent,
                               enableBrowserSharing: enableSharing, close: { showsToolAgent = false }) {
            browserContent
        }
    }

    private var browserContent: some View {
        VStack(spacing: 0) {
            if project.previewConfiguration != nil || detectedPreview != nil || model.projectRuntimeTools[project.id]?.preview != nil {
                previewBar
            }
            if browser.pages.count > 1 { tabs }
            HStack(spacing: 0) {
                panes
                if showsPreviewLogs, let preview = model.projectRuntimeTools[project.id]?.preview {
                    Divider()
                    PreviewLogView(preview: preview).frame(width: 270)
                }
            }
            Divider()
            footer
        }
        .background(Theme.canvas)
        .task(id: browser.selectedPage?.navigationError) {
            let root = project.url
            let detected = await Task.detached { ProjectPreview.detect(at: root) }.value
            if !Task.isCancelled { detectedPreview = detected }
        }
        .sheet(isPresented: $browser.showsHistory) { BrowserLibraryView(browser: browser) }
    }

    // Each WKWebView keeps one stable host across splitting, resizing and tab switches.
    private var panes: some View {
        GeometryReader { geometry in
            let split = browser.visibleSplit
            let width = geometry.size.width
            let available = max(0, width - 8)
            let minimum = min(240, available / 2)
            let left = min(available - minimum, max(minimum, floor(available * browser.splitFraction)))
            ZStack(alignment: .topLeading) {
                ForEach(browser.pages) { page in
                    let right = page.id == split?.second
                    let visible = isVisible && (page.id == browser.selectedPageID || split?.contains(page.id) == true)
                    let paneWidth = split == nil || !visible ? width : right ? available - left : left
                    BrowserPagePane(browser: browser, project: project, page: page, isVisible: visible,
                                    width: paneWidth, detectedPreview: detectedPreview,
                                    chooseAgentAccess: chooseAgentAccess, attachScreenshot: attachScreenshot,
                                    showsToolAgent: showsToolAgent, toggleToolAgent: { showsToolAgent.toggle() })
                        .frame(width: paneWidth, height: geometry.size.height)
                        .background {
                            if visible && split != nil {
                                WorkspacePaneFocus(isVisible: true) {
                                    if browser.selectedPageID != page.id { browser.selectedPageID = page.id }
                                }
                            }
                        }
                        .clipped().offset(x: right ? left + 8 : 0)
                        .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
                }
                if split != nil {
                    Rectangle().fill(Theme.chrome)
                        .overlay { Capsule().fill(.secondary).frame(width: 3, height: 34) }
                        .frame(width: 8, height: geometry.size.height)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStart == nil { dragStart = left }
                                let position = (dragStart ?? left) + value.translation.width
                                browser.splitFraction = min(available - minimum, max(minimum, position)) / max(available, 1)
                            }
                            .onEnded { _ in dragStart = nil })
                        .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                        .help("Drag to resize the split")
                        .offset(x: left)
                }
            }
        }
    }

    private var previewBar: some View {
        let preview = model.projectRuntimeTools[project.id]?.preview
        return HStack(spacing: 10) {
            PreviewStatusLabel(preview: preview)
            if let port = preview?.address?.port {
                Text(verbatim: ":\(port)").monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(preview?.isActive == true ? "Stop" : "Start") {
                if let preview, preview.isActive { preview.stop() }
                else { model.runPreview(for: project) }
            }
            Button(showsPreviewLogs ? "Hide Logs" : "Logs") {
                _ = model.preview(for: project)
                showsPreviewLogs.toggle()
            }
            .accessibilityLabel("Toggle preview logs")
            #if DEBUG
                .background(DebugViewMarker(name: "preview-toggle-logs"))
            #endif
            Button("Settings…") { model.openPreviewSettings(for: project) }
        }
        .font(.system(size: 11)).controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 7).background(Theme.panel)
        #if DEBUG
            .background(DebugViewMarker(name: "preview-status-bar"))
        #endif
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        ForEach(browser.tabStrip, id: \.self) { id in
                            if let page = browser.pages.first(where: { $0.id == id }) {
                                if let pair = browser.splitTabs, pair.first == id,
                                   let other = browser.pages.first(where: { $0.id == pair.second }) {
                                    HStack(spacing: 0) {
                                        tab(page, paired: true)
                                        Divider().frame(height: 16)
                                        tab(other, paired: true)
                                    }
                                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline) }
                                } else { tab(page, paired: false) }
                            }
                        }
                    }
                    .padding(.leading, 8).padding(.top, 7)
                }
                .scrollIndicators(.hidden)
                .onChange(of: browser.visibleSplit?.first ?? browser.selectedPageID, initial: true) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
            if browser.visibleSplit != nil {
                ExitSplitButton(action: browser.exitSplit)
                    .background(SpaceContentMarker(name: "browser-exit-split"))
            }
            browserIconButton("plus", label: "New browser tab (⌘T)") { browser.newTab() }
                .padding(.trailing, 8)
        }
        .frame(height: 41).background(Theme.chrome)
    }

    private func tab(_ page: BrowserPage, paired: Bool) -> some View {
        let selected = page.id == browser.selectedPageID
        let select = {
            browser.selectedPageID = page.id
            if paired { browser.focusSelectedPage() }
        }
        return HStack(spacing: 7) {
            Button(action: select) {
                HStack(spacing: 7) {
                    if page.isLoading {
                        ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                    } else if let favicon = page.favicon {
                        Image(nsImage: favicon).resizable().scaledToFit().frame(width: 14, height: 14)
                    } else { browserSiteIcon(page.url).frame(width: 14, height: 14) }
                    Text(page.title).font(.system(size: 11.5, weight: selected ? .medium : .regular))
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                    if let agent = browser.agentTabs[page.id] {
                        Image(systemName: agent.paused ? "hand.raised" : "cursorarrow.motionlines")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(agent.paused ? "Agent paused" : "Agent-controlled tab")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(BrowserTabInteraction(pageID: page.id, title: page.title,
                select: select, close: { browser.close(page) }, move: { id, after in
                    guard browser.pages.contains(where: { $0.id == id }) else { return false }
                    browser.moveTab(id, before: page.id, after: after)
                    return true
                }).frame(maxWidth: .infinity, maxHeight: .infinity))
            Button { browser.close(page) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary).frame(width: 20, height: 22)
                    .background(hoveredTab == page.id ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain).accessibilityLabel("Close browser tab \(page.title)")
        }
        .padding(.horizontal, 10).frame(width: paired ? 138 : 190, height: 33)
        .background(selected ? Theme.canvas : hoveredTab == page.id ? Theme.surface : .clear,
                    in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
        .overlay(alignment: .bottom) { if selected { Color.accentColor.opacity(0.8).frame(height: 2) } }
        .onHover { hoveredTab = $0 ? page.id : nil }
        .help(page.url?.absoluteString ?? "New tab")
        .contextMenu {
            Button("New Tab") { browser.newTab() }
            Button("Duplicate Tab") { browser.newPage(url: page.url) }
            Button("Reload Tab") { page.reload() }.disabled(page.url == nil)
            if paired {
                Button("Exit Split", action: browser.exitSplit)
            } else if !selected {
                Button("Open in Split View", systemImage: "rectangle.split.2x1") { browser.openSplit(with: page) }
            }
            Divider()
            Button("Close Tab") { browser.close(page) }
            Button("Close Other Tabs") {
                for other in browser.pages where other.id != page.id { browser.close(other) }
            }.disabled(browser.pages.count < 2)
            Button("Reopen Closed Tab") { browser.reopenClosedTab() }.disabled(browser.closedTabs.isEmpty)
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            footerContents(compact: false)
            footerContents(compact: true)
        }
        .font(.system(size: 10.5)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 6).background(Theme.chrome)
    }

    private func footerContents(compact: Bool) -> some View {
        HStack(spacing: 12) {
            WorkspaceSelect(title: "Viewport", selection: $browser.viewport, options: ["Desktop", "Tablet", "Mobile"],
                            label: { ["Tablet": "Tablet · 768", "Mobile": "Mobile · 390"][$0] ?? $0 }, symbol: "macwindow", height: 28)
                .frame(width: 150)
            Button { chooseAgentAccess() } label: {
                if compact { Image(systemName: browser.agentAccessEnabled ? "lock.open.fill" : "lock.fill").frame(width: 24, height: 28) }
                else { Label(browser.agentAccessEnabled ? "Agent access on" : "Agent access off", systemImage: browser.agentAccessEnabled ? "lock.open.fill" : "lock.fill").fixedSize() }
            }
            .buttonStyle(.plain)
            .foregroundStyle(browser.agentAccessEnabled ? Theme.action : Theme.ink)
            .accessibilityLabel("Agent access")
            .accessibilityValue(browser.agentAccessEnabled ? "On" : "Off")
            .help(browser.agentAccessEnabled ? "Agent access is on for all tabs in this project. Click to turn it off." : "Agent access is off for all tabs in this project. Click to turn it on.")
            Spacer(minLength: 0)
            if let page = browser.selectedPage, page.zoom != 1 {
                Button("\(Int(page.zoom * 100))%") { page.zoom = 1 }.buttonStyle(.plain).help("Reset page zoom")
            }
            Button { Task { await browser.annotate() } } label: { Image(systemName: "bubble.left") }
                .buttonStyle(.plain).disabled(browser.selectedPage?.url == nil).help("Comment on an element")
            Button { attachScreenshot() } label: { Image(systemName: "camera") }
                .buttonStyle(.plain).disabled(browser.selectedPage?.url == nil || browser.isCapturing).help("Attach screenshot to chat")
            Button {
                guard let url = browser.selectedPage?.url else { return }
                if url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                else { NSWorkspace.shared.open(url) }
            } label: { Image(systemName: "arrow.up.right.square") }
                .buttonStyle(.plain).disabled(browser.selectedPage?.url == nil).help("Open in your default browser")
        }
    }
}

private struct BrowserPagePane: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: BrowserWorkspace
    let project: Project
    let page: BrowserPage
    let isVisible: Bool
    let width: CGFloat
    let detectedPreview: PreviewConfiguration?
    let chooseAgentAccess: () -> Void
    let attachScreenshot: () -> Void
    let showsToolAgent: Bool
    let toggleToolAgent: () -> Void
    private var selected: Bool { browser.selectedPageID == page.id }
    @State private var showsDownloads = false
    @State private var address = ""
    @State private var suggestionIndex: Int?
    @State private var showsSiteInfo = false
    @State private var showsFind = false
    @FocusState private var addressFocused: Bool
    @FocusState private var findFocused: Bool

    private var suggestions: [BrowserLocation] { browser.library.suggestions(for: address, limit: 5) }
    private var canRecoverPreview: Bool {
        PreviewRecovery.matches(page.url, configuration: project.previewConfiguration ?? detectedPreview,
            runningAddress: model.projectRuntimeTools[project.id]?.preview?.address)
    }

    var body: some View {
        VStack(spacing: 0) {
            if isVisible {
                navigation.zIndex(10)
                status
            }
            pageContent
        }
        .background(Theme.canvas)
        .onAppear { syncAddress() }
        .onChange(of: page.url) { _, _ in
            if !addressFocused { syncAddress() }
        }
        .onChange(of: address) { _, _ in suggestionIndex = nil }
        .onChange(of: browser.addressFocusRequest, initial: true) { _, id in
            guard id == page.id, selected, isVisible else { return }
            browser.addressFocusRequest = nil
            focusAddress()
        }
        .onChange(of: browser.findRequest) { _, _ in if selected { focusFind() } }
        .onChange(of: addressFocused) { _, focused in
            if focused {
                activate()
                DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
            } else { syncAddress() }
        }
        .onChange(of: selected && isVisible) { _, active in
            if !active { addressFocused = false; findFocused = false }
        }
    }

    private func activate() {
        if !selected { browser.selectedPageID = page.id }
    }

    @ViewBuilder private var status: some View {
        if let agent = browser.agentTabs[page.id] {
            HStack(spacing: 8) {
                Label(agent.paused ? "You control this tab" : "Agent-controlled tab",
                      systemImage: agent.paused ? "hand.raised" : "cursorarrow.motionlines")
                if let action = agent.action, !agent.paused {
                    Text(action.dropFirst("browser_".count).replacingOccurrences(of: "_", with: " ").capitalized)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(agent.paused ? "Return to agent" : "Take over") {
                    browser.setAgentPaused(!agent.paused, pageID: page.id)
                }
            }
            .font(.caption).padding(.horizontal, 12).padding(.vertical, 6)
            .background(Theme.panel)
        }
        GeometryReader { geometry in
            Rectangle().fill(Color.accentColor)
                .frame(width: geometry.size.width * (page.isLoading ? max(0.03, page.progress) : 0))
                .animation(.easeOut(duration: 0.2), value: page.progress)
        }
        .frame(height: 2).background(Theme.hairline)
        if selected, let error = browser.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.attention)
                Text(error).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { browser.errorMessage = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss browser error")
            }
            .padding(12).background(Theme.attention.opacity(0.08))
        }
        if page.isRecording {
            Label("Recording QA journey", systemImage: "record.circle.fill")
                .foregroundStyle(Theme.attention).padding(6)
        }
        if selected, showsFind { findBar }
        if selected, browser.annotation != nil { annotationForm }
        if page.isAnnotating {
            HStack {
                Label("Click an element in the page to leave feedback.", systemImage: "cursorarrow")
                Spacer()
                Button("Cancel") { Task { await browser.annotate() } }
            }
            .font(.system(size: 12)).padding(10).background(Color.accentColor.opacity(0.08))
        }
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            browserIconButton("chevron.left", label: "Back (⌘[)") { page.webView.goBack() }
                .disabled(!page.canGoBack)
                .contextMenu { historyMenu(backwards: true) }
            if width >= 300 {
                browserIconButton("chevron.right", label: "Forward (⌘])") { page.webView.goForward() }
                    .disabled(!page.canGoForward)
                    .contextMenu { historyMenu(backwards: false) }
            }
            browserIconButton(page.isLoading ? "xmark" : "arrow.clockwise",
                       label: page.isLoading ? "Stop loading (Esc)" : "Reload page (⌘R)") {
                if page.isLoading { page.webView.stopLoading() }
                else { page.reload() }
            }.disabled(page.url == nil)
            if browser.pages.count <= 1 {
                browserIconButton("plus", label: "New browser tab (⌘T)") { browser.newTab() }
            }
            addressBar.padding(.horizontal, 5).layoutPriority(1)
            if width >= 460 {
                browserIconButton("clock", label: "History and bookmarks") { browser.showLibrary("History") }
                browserIconButton("arrow.down.circle", label: "Downloads") { showsDownloads.toggle() }
                    .overlay(alignment: .topTrailing) {
                        if browser.downloads.contains(where: { $0.isRunning }) {
                            Circle().fill(Color.accentColor).frame(width: 5, height: 5).allowsHitTesting(false)
                        }
                    }
            }
            if selected { ToolAgentButton(kind: .browser, isOpen: showsToolAgent, action: toggleToolAgent) }
            browserMenu
                .popover(isPresented: $showsDownloads, arrowEdge: .bottom) { downloadsPanel }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.canvas)
    }

    private var addressBar: some View {
        HStack(spacing: 6) {
            Button { showsSiteInfo.toggle() } label: {
                Image(systemName: addressFocused ? "magnifyingglass" : securitySymbol)
                    .foregroundStyle(.secondary).frame(width: 23, height: 25)
            }
            .buttonStyle(.plain).help("Page information").accessibilityLabel("Page information")
            .popover(isPresented: $showsSiteInfo) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(page.url?.host ?? "Project browser").font(.headline)
                    Text(siteDescription).font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("Cookies and sign-ins are saved separately for this project.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }.padding(18).frame(width: 280, alignment: .leading)
            }
            TextField("Search or enter address", text: $address)
                .textFieldStyle(.plain).font(.system(size: 12)).focused($addressFocused)
                .onSubmit {
                    if let suggestionIndex, suggestions.indices.contains(suggestionIndex) {
                        open(suggestions[suggestionIndex].url.absoluteString)
                    } else { open(address) }
                }
                .onKeyPress(.downArrow) {
                    guard !suggestions.isEmpty else { return .ignored }
                    suggestionIndex = min((suggestionIndex ?? -1) + 1, suggestions.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    suggestionIndex = suggestionIndex.flatMap { $0 > 0 ? $0 - 1 : nil }
                    return .handled
                }
                .onKeyPress(.escape) { addressFocused = false; syncAddress(); return .handled }
                .accessibilityLabel("Browser address")
            if let url = page.url, width >= 350 {
                browserIconButton(browser.library.isBookmarked(url) ? "star.fill" : "star", label: "Bookmark this page (⌘D)") {
                    browser.toggleBookmark()
                }
                .foregroundStyle(browser.library.isBookmarked(url) ? Color.accentColor : .secondary)
            }
        }
        .padding(.horizontal, 7).frame(height: 34)
        .background(addressFocused ? Theme.canvas : Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(addressFocused ? Color.accentColor.opacity(0.75) : Theme.hairline, lineWidth: addressFocused ? 1.5 : 1) }
        .overlay(alignment: .top) {
            if addressFocused, !suggestions.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, location in
                        Button { open(location.url.absoluteString) } label: {
                            locationRow(location)
                                .padding(8).background(suggestionIndex == index ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    }
                }
                .padding(5).floatingPanel(cornerRadius: 9).padding(.top, 40)
            }
        }
    }

    private var browserMenu: some View {
        Menu {
            if width < 460 {
                Button("History and Bookmarks") { browser.showLibrary("History") }
                Button("Downloads") { showsDownloads = true }
                if width < 300 {
                    Button("Forward") { page.webView.goForward() }.disabled(!page.canGoForward)
                }
                Divider()
            }
            Button("New Tab", action: browser.newTab)
            Button("Reopen Closed Tab", action: browser.reopenClosedTab).disabled(browser.closedTabs.isEmpty)
            Button("Open HTML File…", action: chooseFile)
            Divider()
            Button("Find in Page…", action: focusFind).disabled(page.url == nil)
            Menu("Page Zoom · \(Int(page.zoom * 100))%") {
                Button("Zoom In") { page.changeZoom(0.1) }
                Button("Zoom Out") { page.changeZoom(-0.1) }
                Button("Actual Size") { page.zoom = 1 }
            }
            Menu("Bookmarks") {
                Button("Bookmark This Page", action: browser.toggleBookmark).disabled(page.url == nil)
                Button("Manage Bookmarks…") { browser.showLibrary("Bookmarks") }
                Divider()
                ForEach(browser.library.bookmarks) { location in
                    Button(location.title) { open(location.url.absoluteString) }
                }
                if browser.library.bookmarks.isEmpty { Text("No bookmarks yet") }
            }
            Divider()
            Button("Website Data…") { browser.showLibrary("Website Data") }
            Button("Comment on an Element") { Task { await browser.annotate() } }.disabled(page.url == nil)
            Button("Attach Screenshot to Chat") { attachScreenshot() }
                .disabled(page.url == nil || browser.isCapturing)
            Menu("Agent Access") {
                Button(browser.agentAccessEnabled ? "Turn off sharing" : "Allow browser sharing…") { chooseAgentAccess() }
                Text("Applies to every tab in this project and is saved between app restarts.")
                Text("Page content is shared when you use browser tools or attach feedback.")
            }
        } label: { Image(systemName: "ellipsis").frame(width: 27, height: 28) }
        .menuStyle(.borderlessButton).fixedSize().help("Browser menu").accessibilityLabel("Browser menu")
    }

    private var pageContent: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, browser.viewport == "Mobile" ? 390 : browser.viewport == "Tablet" ? 768 : geometry.size.width)
            ZStack {
                Theme.surface
                BrowserWebView(page: page, isActive: isVisible)
                    .frame(width: width, height: geometry.size.height).clipped()
                if isVisible && page.url == nil { startPage }
                else if isVisible, let error = page.navigationError {
                    VStack(spacing: 14) {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 30)).foregroundStyle(.secondary)
                        Text("Couldn't load this page").font(.system(size: 20, weight: .semibold))
                        Text(page.url?.absoluteString ?? "").font(.system(size: 12)).textSelection(.enabled)
                        Text(error).font(.system(size: 12)).foregroundStyle(.secondary)
                        if canRecoverPreview {
                            previewRecovery
                        } else if page.url.map(BrowserAddress.isLocal) == true {
                            Text("Make sure your development server is running.").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        if !canRecoverPreview {
                            Button("Try Again") { page.reload() }.buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                        }
                    }
                    .multilineTextAlignment(.center).padding(30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
                }
            }
        }.clipped()
    }

    private var previewRecovery: some View {
        let preview = model.projectRuntimeTools[project.id]?.preview
        return VStack(spacing: 10) {
            if preview?.state == .starting {
                HStack { ProgressView().controlSize(.small); Text("Starting project preview…") }
            } else if let error = preview?.error {
                Text(error).foregroundStyle(Theme.attention).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(preview?.state == .running ? "The project preview is running. Reload this page or check its logs." : "Your project's preview server is stopped. Start it to reopen this page.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button(preview?.state == .failed ? "Retry Preview" : "Start Preview") {
                    activate()
                    model.runPreview(for: project, recovering: page)
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true)).disabled(preview?.isActive == true)
                #if DEBUG
                    .background(DebugViewMarker(name: "browser-start-project-preview"))
                #endif
                Button("Reload Page") { page.reload() }
                    .disabled(preview?.state == .starting)
            }
            Button("Preview Settings & Logs…") { model.openPreviewSettings(for: project) }.buttonStyle(.link)
        }
        .font(.system(size: 12)).controlSize(.small)
    }

    private var startPage: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "globe").font(.system(size: 30, weight: .light)).foregroundStyle(Color.accentColor).padding(.bottom, 5)
                        Text("Preview your project").font(.title.bold())
                        Text("Choose a local port or file. Press ⌘L to enter a web address.").foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach([3000, 5173, 8080], id: \.self) { port in
                            Button { open("http://localhost:\(port)") } label: {
                                HStack {
                                    Image(systemName: "network").foregroundStyle(Theme.action)
                                    Text(verbatim: "localhost:\(port)").font(.body.monospaced())
                                    Spacer()
                                    Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                                }
                            }.buttonStyle(WorkspaceButtonStyle())
                        }
                        Button("Open HTML file…", systemImage: "doc", action: chooseFile)
                            .buttonStyle(WorkspaceButtonStyle(kind: .quiet))
                    }
                    if !browser.library.bookmarks.isEmpty {
                        startSection("BOOKMARKS", locations: Array(browser.library.bookmarks.prefix(4)))
                    }
                    if !browser.library.history.isEmpty {
                        startSection("RECENTLY VISITED", locations: Array(browser.library.history.prefix(4)))
                    }
                    Text("Browsing data stays with this project. Agent access is controlled separately.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: 480).padding(32).frame(maxWidth: .infinity)
                .padding(.top, max(16, geometry.size.height * 0.10))
            }.background(Theme.canvas)
        }
    }

    private func startSection(_ title: String, locations: [BrowserLocation]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(locations) { location in
                Button { open(location.url.absoluteString) } label: { locationRow(location).padding(.vertical, 4) }
                    .buttonStyle(.plain)
            }
        }
    }

    private var downloadsPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Downloads").font(.headline)
            if browser.downloads.isEmpty {
                Text("Downloaded files appear here.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(browser.downloads) { download in
                        HStack {
                            Image(systemName: download.state == .failed ? "exclamationmark.triangle" : "doc")
                                .foregroundStyle(download.state == .failed ? Theme.attention : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(download.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(download.status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                if download.state == .downloading {
                                    if let progress = download.fractionCompleted { ProgressView(value: progress) }
                                    else { ProgressView().controlSize(.mini) }
                                }
                            }
                            Spacer()
                            if download.canCancel {
                                Button("Cancel") { download.cancel() }.controlSize(.small)
                            } else if download.state == .completed, let url = download.fileURL {
                                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                                    .help("Show in Finder")
                            } else if download.canRetry {
                                Button("Retry") { download.retry() }.controlSize(.small)
                            }
                        }
                    }
                }
            }.frame(maxHeight: 300)
        }.padding(16).frame(width: 330)
    }

    private var findBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in page", text: Binding(get: { page.findText }, set: {
                page.findText = $0; page.find()
            }))
            .textFieldStyle(.plain).focused($findFocused).onSubmit { page.find() }
            .task { findFocused = true }
            .accessibilityLabel("Find in page")
            if page.findFound == false { Text("No matches").foregroundStyle(.secondary) }
            browserIconButton("chevron.up", label: "Previous match") { page.find(backwards: true) }
            browserIconButton("chevron.down", label: "Next match") { page.find() }
            browserIconButton("xmark", label: "Close find") { closeFind() }
        }
        .font(.system(size: 12)).padding(.horizontal, 14).padding(.vertical, 5).background(Theme.panel)
        .onKeyPress(.escape) { closeFind(); return .handled }
    }

    private var annotationForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(browser.annotation?["selector"]?.string ?? "Selected element", systemImage: "cursorarrow.click")
                    .font(Theme.codeSmall).lineLimit(1)
                Spacer()
                Button { browser.clearFeedback() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Cancel browser comment")
            }
            HStack {
                TextField("What should change here?", text: $browser.comment).textFieldStyle(.workspace)
                Button(browser.isCapturing ? "Capturing…" : "Add to Message") { attachScreenshot() }
                    .disabled(browser.isCapturing || browser.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("Includes the page URL, element, viewport, and a screenshot. Review your draft before sending.")
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
        }.padding(12).background(Color.accentColor.opacity(0.07))
    }

    private func historyMenu(backwards: Bool) -> some View {
        let list = page.webView.backForwardList
        let items = backwards ? Array(list.backList.reversed()) : list.forwardList
        return ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            Button(item.title ?? item.url.absoluteString) { page.webView.go(to: item) }
        }
    }

    private func locationRow(_ location: BrowserLocation) -> some View {
        HStack(spacing: 10) {
            browserSiteIcon(location.url).frame(width: 24, height: 24).background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(location.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(location.url.absoluteString).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if browser.library.isBookmarked(location.url) { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
        }.contentShape(Rectangle())
    }

    private var securitySymbol: String {
        guard let url = page.url else { return "magnifyingglass" }
        if url.isFileURL { return "doc.text" }
        return url.scheme == "https" ? "lock" : "info.circle"
    }

    private var siteDescription: String {
        guard let url = page.url else { return "Search with DuckDuckGo or enter a website address." }
        if url.isFileURL { return "A local file inside this project." }
        return url.scheme == "https" ? "The connection to this site is encrypted with HTTPS." : "This page uses HTTP. The connection is not encrypted."
    }

    private func syncAddress() { address = page.url?.absoluteString ?? "" }
    private func focusFind() {
        activate()
        addressFocused = false
        showsFind = true
        DispatchQueue.main.async { findFocused = true }
    }
    private func focusAddress() {
        syncAddress()
        addressFocused = true
        DispatchQueue.main.async {
            addressFocused = true
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }
    private func closeFind() {
        showsFind = false; findFocused = false
        page.findText = ""; page.find()
        page.webView.window?.makeFirstResponder(page.webView)
    }
    private func open(_ text: String) {
        addressFocused = false
        activate()
        browser.navigate(text)
        syncAddress()
        page.webView.window?.makeFirstResponder(page.webView)
    }
    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.directoryURL = browser.root
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url.absoluteString)
    }
}

@MainActor private func browserSiteIcon(_ url: URL?) -> some View {
    Group {
        if let host = url?.host, let first = host.replacingOccurrences(of: "www.", with: "").first {
            Text(String(first).uppercased()).font(.system(size: 11, weight: .semibold, design: .rounded))
        } else { Image(systemName: url?.isFileURL == true ? "doc.text" : "globe").font(.system(size: 12)) }
    }.foregroundStyle(.secondary)
}

@MainActor private func browserIconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).font(.system(size: 12)).frame(width: 27, height: 28).contentShape(Rectangle()) }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
}

private struct BrowserWebView: NSViewRepresentable {
    let page: BrowserPage
    let isActive: Bool
    func makeNSView(context: Context) -> WKWebView { page.webView }
    func updateNSView(_ view: WKWebView, context: Context) {
        if view.isHidden == isActive { view.isHidden = !isActive }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WKWebView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 1000, height: proposal.height ?? 700)
    }
}
