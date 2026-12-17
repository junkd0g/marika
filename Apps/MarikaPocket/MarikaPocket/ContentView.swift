import SwiftUI

let pocketTint = Color(red: 0.22, green: 0.37, blue: 0.96)

struct ContentView: View {
    @Environment(AppState.self) private var state
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0
    @State private var conversationTab = 0
    var body: some View {
        Group {
            if state.connection == nil { ConnectView() }
            else {
                TabView(selection: $tab) {
                    NavigationStack {
                        ActivityView(open: { open($0, from: 0) })
                            .navigationDestination(item: destination(in: 0)) { id in ConversationView(sessionID: id) }
                    }.tabItem { Label("Activity", systemImage: "waveform.path") }.tag(0)
                    NavigationStack {
                        ProjectListView(open: { open($0, from: 1) }, newChat: { id in
                            routeConversation(to: 1)
                            Task { await state.newChat(id) }
                        })
                        .navigationDestination(item: destination(in: 1)) { id in ConversationView(sessionID: id) }
                    }.tabItem { Label("Projects", systemImage: "square.stack.3d.up") }.tag(1)
                    NavigationStack { PocketWorkflowsView() }.tabItem { Label("Runs", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }.tag(3)
                    NavigationStack { ConnectionView() }.tabItem { Label("Connection", systemImage: "desktopcomputer") }.tag(2)
                }
            }
        }.tint(pocketTint)
            .task(id: "\(state.connectionID)-\(state.selectedSessionID?.uuidString ?? "")-\(scenePhase)") {
                guard scenePhase == .active else { return }
                await state.runLiveUpdates()
            }
            .onOpenURL { url in
                Task {
                    let previous = state.connectionID
                    await state.pair(url)
                    if previous != state.connectionID { conversationTab = 0; tab = 0 }
                }
            }
            .task(id: state.connectionID) {
                if state.connection != nil, state.workflowAlerts { await state.requestWorkflowAlerts() }
            }
            .onReceive(NotificationCenter.default.publisher(for: PocketPushDelegate.registered)) { notice in
                if let token = notice.object as? String { Task { await state.configureWorkflowAlerts(token: token) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: PocketPushDelegate.failed)) { notice in
                state.workflowAlertError = notice.object as? String
            }
    }

    private func open(_ id: UUID, from sourceTab: Int) {
        routeConversation(to: sourceTab)
        Task { await state.open(id) }
    }

    private func routeConversation(to sourceTab: Int) {
        guard conversationTab != sourceTab else { return }
        state.selectedSessionID = nil
        conversationTab = sourceTab
    }

    private func destination(in sourceTab: Int) -> Binding<UUID?> {
        Binding(
            get: { conversationTab == sourceTab ? state.selectedSessionID : nil },
            set: { if conversationTab == sourceTab { state.selectedSessionID = $0 } })
    }
}

private struct PocketWorkflowsView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        List {
            Section("Workflow runs") {
                if state.snapshot?.workflows?.isEmpty != false {
                    Text("Runs from shared projects appear here.").foregroundStyle(.secondary)
                }
                ForEach(state.snapshot?.workflows ?? []) { run in
                    NavigationLink { PocketWorkflowDetail(initial: run) } label: {
                        LabeledContent(run.name, value: run.status == .approval ? "Needs review" : run.status.rawValue.capitalized)
                    }
                }
            }
            Section("Notifications") {
                if state.workflowAlerts {
                    Button("Turn off approval alerts") { Task { await state.configureWorkflowAlerts(token: nil) } }
                } else {
                    Button("Enable approval alerts") { Task { await state.requestWorkflowAlerts() } }
                }
                if let error = state.workflowAlertError { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Runs")
        .refreshable { await state.refresh() }
    }
}

private struct PocketWorkflowDetail: View {
    @Environment(AppState.self) private var state
    let initial: PocketWorkflow
    @State private var review: PocketWorkflowReview?
    @State private var error: String?
    @State private var acting = false
    @State private var confirmStop = false
    private var selected: PocketWorkflow { review?.workflow ?? initial }
    private var latest: PocketWorkflow { state.snapshot?.workflows?.first(where: { $0.id == initial.id }) ?? initial }

    var body: some View {
        List {
            if let review {
                Section("Status") {
                    Text(review.workflow.status == .approval ? "Needs review" : review.workflow.status.rawValue.capitalized)
                    if let error = review.error { Text(error).foregroundStyle(.secondary) }
                }
                Section("Steps and evidence") {
                    ForEach(review.steps) { step in
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent(step.name, value: step.status.capitalized)
                            if !step.output.isEmpty {
                                Text(step.output).font(.footnote).textSelection(.enabled)
                            }
                            if let digest = step.sourceDigest {
                                Text("Source " + String(digest.prefix(12))).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    if selected.status == .approval { Button("Approve and continue") { perform("approve") }.disabled(acting) }
                    if [.interrupted, .failed].contains(selected.status) { Button("Retry unfinished steps") { perform("retry") }.disabled(acting) }
                    if [.ready, .running, .approval, .interrupted].contains(selected.status) {
                        Button("Stop run", role: .destructive) { confirmStop = true }.disabled(acting)
                    }
                }
            } else if error == nil { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(initial.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: latest.revision) { await load(latest) }
        .refreshable { await load(latest) }
        .confirmationDialog("Stop this run?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop run", role: .destructive) { perform("stop") }
        }
    }

    private func load(_ run: PocketWorkflow) async {
        do {
            let value = try await state.reviewWorkflow(run)
            guard !Task.isCancelled, !acting else { return }
            review = value; error = nil
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func perform(_ decision: String) {
        let run = selected
        acting = true
        Task {
            defer { acting = false }
            do { review = try await state.reviewWorkflow(run, decision: decision); error = nil }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct ConnectView: View {
    @Environment(AppState.self) private var state
    @State private var link = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 16) {
                        Image("BrandMark").resizable().scaledToFit().frame(width: 80, height: 80).clipShape(RoundedRectangle(cornerRadius: 22))
                        Text("Marika\nPocket").font(.system(size: 48, weight: .bold, design: .rounded)).lineSpacing(-4)
                        Text("Your projects. Your agents.\nRight here on your iPhone.").font(.title3).foregroundStyle(.secondary)
                    }.padding(.top, 32)
                    VStack(alignment: .leading, spacing: 16) {
                        Label("Open Marika on your Mac", systemImage: "desktopcomputer")
                        Label("Settings → Pocket → Connect", systemImage: "link")
                        Label("Scan the QR code with Camera", systemImage: "qrcode.viewfinder")
                    }.font(.callout).padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Or paste a pairing link").font(.headline)
                        TextField("marika-pocket://pair…", text: $link).textContentType(.URL).keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                            .padding(14).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12)).accessibilityIdentifier("pairing-link")
                        Button { if let url = URL(string: link) { Task { await state.pair(url) } } } label: {
                            HStack { Spacer(); if state.connecting { ProgressView().tint(.white) }; Text(state.connecting ? "Connecting…" : "Connect to your Mac").bold(); Spacer() }.padding(.vertical, 8)
                        }.buttonStyle(.borderedProminent).disabled(link.isEmpty || state.connecting).accessibilityIdentifier("connect-mac")
                    }
                    if let error = state.error { Text(error).font(.callout).foregroundStyle(.red) }
                    Label("Works over cellular and Wi-Fi. Your agents stay on your Mac.", systemImage: "lock.shield").font(.footnote).foregroundStyle(.secondary)
                }.padding(24)
            }.background(Color(uiColor: .systemGroupedBackground))
        }
    }
}
