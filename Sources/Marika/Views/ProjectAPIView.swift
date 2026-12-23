import MarikaCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectAPIView: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        Group {
            if let workspace = model.projectRuntimeTools[project.id]?.api {
                APIPlaygroundView(project: project, workspace: workspace)
            } else { ProgressView().controlSize(.small) }
        }
        .task {
            if model.projectRuntimeTools[project.id]?.api == nil { model.runtimeTools(for: project.id).api = APIWorkspace() }
            if let id = project.apiAgentID { await model.open(id) }
        }
    }
}

private struct APIPlaygroundView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @Bindable var workspace: APIWorkspace
    @State private var showsToolAgent = false
    @State private var showEnvironment = false
    @State private var showsNewRequest = false
    @State private var quickMethod = "GET"
    @State private var quickURL = ""
    @State private var quickError: String?
    @State private var choosingFile = false
    @State private var routes: [APIEndpoint] = []
    @State private var importFailure: String?
    @State private var reviewingImport = false

    private var emptyRequests: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Start a request").font(.title2.bold())
                HStack {
                    WorkspaceSelect(title: "HTTP method", selection: $quickMethod, options: ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"], label: { $0 }).frame(width: 104)
                    TextField("Enter an HTTP or HTTPS URL", text: $quickURL).textFieldStyle(.workspace).onSubmit(createQuickRequest)
                    Button("Review request", action: createQuickRequest).buttonStyle(WorkspaceButtonStyle(kind: .primary)).disabled(quickURL.isEmpty)
                }
                if let quickError { Text(quickError).foregroundStyle(Theme.attention) }
                Text("Review headers and parameters before sending.").foregroundStyle(.secondary)
                Divider()
                Text("Create a collection").font(.headline)
                HStack {
                    WorkspaceGlyph(name: "doc.text")
                    Text("Import routes from local OpenAPI 3 JSON.")
                    Spacer()
                    Button("Choose file…") { choosingFile = true }
                }.workspaceCard()
                HStack {
                    WorkspaceGlyph(name: "sparkles")
                    Text("Ask an agent to find endpoints in this project.")
                    Spacer()
                    Button("Generate with AI") { generate() }.disabled(generating)
                }.workspaceCard()
            }.buttonStyle(WorkspaceButtonStyle()).padding(26).frame(maxWidth: 820)
        }.frame(maxWidth: .infinity)
    }

    private func createQuickRequest() {
        do {
            let endpoint = try APIEndpoint.requestDraft(method: quickMethod, address: quickURL)
            try workspace.add(endpoint, to: project, model: model)
            quickURL = ""; quickError = nil
        } catch { quickError = error.localizedDescription }
    }

    private var entries: [APIRequestItem] {
        project.apiRequests.map {
            APIRequestItem(source: $0, saved: project.apiDrafts?[$0.id], draft: workspace.drafts[$0.id])
        }
    }
    private var filtered: [APIRequestItem] { entries.filter { $0.matches(workspace.filter) } }
    private var selected: APIRequestItem? { entries.first { $0.id == workspace.selectedRequestID } }
    private var agent: SessionController? { project.apiAgentID.flatMap { model.controllers[$0] } }

    private var agentTarget: ToolAgentTarget? {
        guard let selected, let draft = workspace.drafts[selected.id] else { return nil }
        return .api(endpoint: selected.source, draft: draft)
    }

    var body: some View {
        ToolAgentLayout(project: project, kind: .api, target: agentTarget, isOpen: showsToolAgent,
                        close: { showsToolAgent = false }) {
            playground
        }
    }

    private var playground: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header(compact: geometry.size.width < 760)
                if let error = workspace.generatingError { notice(error, symbol: "exclamationmark.triangle", color: .red) }
                if let agent, agent.isBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text(agent.pendingApproval == nil ? agent.activity ?? "Reading project routes…" : "Collection agent needs your approval")
                        Spacer()
                        Button(agent.pendingApproval == nil ? "Open Chat" : "Review Approval") { model.openAgentChat(agent.id) }
                    }.font(.caption).padding(12).background(Theme.panel)
                }
                environment
                Divider()
                if entries.isEmpty {
                    emptyRequests
                } else if geometry.size.width >= 760 {
                    HStack(spacing: 0) {
                        requestList.frame(width: min(340, max(230, geometry.size.width * 0.2)))
                        Divider()
                        detail
                    }
                } else {
                    VStack(spacing: 0) {
                        compactNavigation(inline: geometry.size.width >= 510)
                        Divider()
                        detail
                    }
                }
            }
        }
        .background(Theme.canvas)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                routes = try OpenAPIRoutes.read(handle.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data())
                reviewingImport = true
            } catch { importFailure = error.localizedDescription }
        }
        .alert("Couldn’t import routes", isPresented: Binding(get: { importFailure != nil }, set: { if !$0 { importFailure = nil } })) {
            Button("OK") { importFailure = nil }
        } message: { Text(importFailure ?? "") }
        .sheet(isPresented: $reviewingImport) {
            OpenAPIImportView(routes: routes) { selected in
                guard let first = selected.first else { return }
                model.updateProject(project.id) { $0.manualAPIRequests = ($0.manualAPIRequests ?? []) + selected }
                workspace.filter = ""
                workspace.select(first, project: project)
            }
        }
        .sheet(isPresented: $showsNewRequest) {
            APINewRequestView { try workspace.add($0, to: project, model: model) }
        }
        .task(id: entries.map(\.id)) {
            if let selected { workspace.select(selected.source, project: project) }
            else if let first = entries.first { workspace.select(first.source, project: project) }
        }
    }

    private var generating: Bool { workspace.generating || agent?.isBusy == true }
    private func generate() { Task { await workspace.generate(project, model: model) } }

    private func header(compact: Bool) -> some View {
        let collectionTitle = project.apiCollection == nil ? "Generate collection" : "Regenerate collection"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("API Client").font(compact ? .title2.weight(.semibold) : Theme.displayTitle).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(project.name).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let id = project.apiAgentID {
                Button("Open collection agent", systemImage: "bubble.left") { model.openAgentChat(id) }
                    .labelStyle(.iconOnly).buttonStyle(WorkspaceButtonStyle(compact: true))
                    .help("Open collection agent")
            }
            if !entries.isEmpty {
                Button { choosingFile = true } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Import OpenAPI JSON").accessibilityLabel("Import OpenAPI JSON")
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                if compact {
                    Button(collectionTitle, systemImage: "arrow.clockwise") { generate() }
                        .labelStyle(.iconOnly).buttonStyle(WorkspaceButtonStyle(compact: true))
                        .help(collectionTitle).disabled(generating)
                } else {
                    Button(collectionTitle, systemImage: "arrow.clockwise") { generate() }
                        .buttonStyle(WorkspaceButtonStyle(compact: true)).disabled(generating)
                }
            }
            ToolAgentButton(kind: .api, isOpen: showsToolAgent) { showsToolAgent.toggle() }
            Button("New request", systemImage: "plus") { showsNewRequest = true }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true)).fixedSize()
                #if DEBUG
                .background(DebugViewMarker(name: "api-new-request"))
                #endif
        }.padding(.horizontal, compact ? 16 : 22).padding(.vertical, compact ? 10 : 14)
    }

    private var search: some View {
        WorkspaceSearchField(placeholder: "Find a request", text: $workspace.filter)
            .accessibilityLabel("Find API requests")
            .onExitCommand { workspace.filter = "" }
    }

    private var requestList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Collection").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(filtered.count) \(filtered.count == 1 ? "request" : "requests")").font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 16)
            search
            if filtered.isEmpty {
                ContentUnavailableView("No matching requests", systemImage: "magnifyingglass",
                                       description: Text("Try a method, name or path."))
            } else {
                List(selection: Binding(get: { workspace.selectedRequestID }, set: { id in
                    if let item = entries.first(where: { $0.id == id }) { workspace.select(item.source, project: project) }
                })) {
                    ForEach(filtered) { endpoint in
                        HStack(alignment: .top, spacing: 8) {
                            APIMethodBadge(method: endpoint.method)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(endpoint.name).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                Text(endpoint.path).font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            if workspace.runningRequests.contains(endpoint.id) { ProgressView().controlSize(.mini) }
                            else if workspace.hasChanges(endpoint.id) { Circle().fill(Color.accentColor).frame(width: 5, height: 5).padding(.top, 5).help("Unsaved changes") }
                        }.padding(.vertical, 6).tag(endpoint.id).listRowSeparator(.hidden).help(endpoint.method + " " + endpoint.path)
                    }
                }.listStyle(.plain).tint(Theme.action).scrollContentBackground(.hidden).padding(.horizontal, -6)
            }
        }.padding(.horizontal, 12).background(Theme.panel)
    }

    private func compactNavigation(inline: Bool) -> some View {
        let layout = inline ? AnyLayout(HStackLayout(spacing: 9)) : AnyLayout(VStackLayout(spacing: 9))
        return layout {
            search
            WorkspaceSelect(title: "Choose API request",
                selection: Binding(get: { workspace.selectedRequestID ?? "" }, set: { id in
                    if let item = entries.first(where: { $0.id == id }) { workspace.select(item.source, project: project) }
                }), options: filtered.map(\.id), label: { id in
                    if filtered.isEmpty { return "No matching requests" }
                    return entries.first { $0.id == id }.map { $0.method + " · " + $0.name } ?? "Choose a request"
                }, symbol: "list.bullet", height: 36)
                .disabled(filtered.isEmpty)
        }.padding(.horizontal, 16).padding(.vertical, 10).background(Theme.panel)
    }

    @ViewBuilder private var detail: some View {
        if let selected, let draft = workspace.drafts[selected.id] {
            APIRequestDetail(project: project, endpoint: selected.source, workspace: workspace,
                             draft: Binding(get: { workspace.drafts[selected.id] ?? draft }, set: { workspace.drafts[selected.id] = $0 }),
                             openEnvironment: { showEnvironment = true })
                .id(selected.id)
        } else { ContentUnavailableView("Choose a request", systemImage: "sidebar.left") }
    }

    @ViewBuilder private var environment: some View {
        if let plan = project.apiCollection, plan.startupNote != nil || !(plan.composeFiles ?? []).isEmpty {
            DisclosureGroup("Project environment", isExpanded: $showEnvironment) {
                VStack(alignment: .leading, spacing: 10) {
                    if let note = plan.startupNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                    if !(plan.composeFiles ?? []).isEmpty {
                        HStack {
                            composeButton("Start project", ["up", "--build", "-d"])
                            composeButton("Status", ["ps", "--all"])
                            composeButton("Logs", ["logs", "--tail", "40", "--no-color"])
                            Spacer()
                            composeButton("Stop", ["stop"])
                        }.disabled(workspace.busy)
                        Text((["docker"] + plan.composeArguments(projectID: project.id) + ["up", "--build", "-d"]).joined(separator: " "))
                            .font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if !workspace.log.isEmpty {
                        ScrollView { SelectableMessageText(workspace.log, markdown: false, font: .monospacedSystemFont(ofSize: 11, weight: .regular)) }
                            .frame(maxHeight: 100)
                    }
                }.padding(.top, 10)
            }.font(.system(size: 12)).padding(.horizontal, 18).padding(.bottom, 12)
        }
    }

    private func composeButton(_ title: String, _ arguments: [String]) -> some View {
        Button(title) { Task { await workspace.compose(arguments, project: project, environment: model.gitEnvironment) } }
    }
    private func notice(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(color.opacity(0.06))
    }
}

private struct APIRequestDetail: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let endpoint: APIEndpoint
    @Bindable var workspace: APIWorkspace
    @Binding var draft: APIRequestDraft
    var openEnvironment: () -> Void
    @State private var section = ""
    @State private var resizedRequestHeight: CGFloat?
    @State private var dragStartHeight: CGFloat?

    private var sending: Bool { workspace.runningRequests.contains(endpoint.id) }
    private var sections: [String] {
        switch draft.method {
        case "GRAPHQL": ["Operation", "Variables", "Headers", "Compare"]
        case "GRPC": ["Message", "Metadata", "Schema", "Compare"]
        default: ["Parameters", "Headers", "Body", "Compare"]
        }
    }
    private var requestURL: String { draft.requestURL() }
    private var initialSection: String {
        if draft.method == "GRAPHQL" { return "Operation" }
        if draft.method == "GRPC" { return "Message" }
        return !draft.body.isEmpty && !["GET", "HEAD"].contains(draft.method) ? "Body" : "Parameters"
    }

    var body: some View {
        GeometryReader { geometry in
            let height = requestHeight(in: geometry.size.height)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(endpoint.name).font(.title2.weight(.semibold)).lineLimit(2)
                            Spacer(minLength: 8)
                            if !endpoint.source.isEmpty {
                                Button("Source", systemImage: "chevron.left.forwardslash.chevron.right") {
                                    model.openLocation(path: endpoint.source, line: endpoint.line ?? 1, root: project.url)
                                }.buttonStyle(WorkspaceButtonStyle(compact: true))
                                    .help(endpoint.source + ":" + String(endpoint.line ?? 1))
                            }
                            Button(workspace.hasChanges(endpoint.id) ? "Save changes" : "Saved", systemImage: workspace.hasChanges(endpoint.id) ? "square.and.arrow.down" : "checkmark") {
                                workspace.save(endpoint, project: project, model: model)
                            }.buttonStyle(WorkspaceButtonStyle(kind: workspace.hasChanges(endpoint.id) ? .primary : .quiet, compact: true))
                                .disabled(!workspace.hasChanges(endpoint.id) || sending)
                                #if DEBUG
                                .background(DebugViewMarker(name: workspace.hasChanges(endpoint.id) ? "api-save-request" : "api-request-saved"))
                                #endif
                        }
                        if let error = workspace.requestErrors[endpoint.id] { Text(error).font(.caption).foregroundStyle(.red) }
                        requestAddress(wide: geometry.size.width >= 650)
                        if !draft.validationErrors.isEmpty {
                            Label(draft.validationErrors.joined(separator: "\n"), systemImage: "exclamationmark.circle")
                                .font(.caption).foregroundStyle(Theme.attention).fixedSize(horizontal: false, vertical: true)
                        }
                        if workspace.canUndoRestore(endpoint.id) {
                            HStack {
                                Text("Restored request from history").foregroundStyle(.secondary)
                                Button("Undo restore") { workspace.undoRestore(endpoint.id) }.disabled(sending)
                            }.font(.caption)
                        }
                        WorkspaceTabPicker("Request section", selection: $section, options: sections)
                            #if DEBUG
                            .background(DebugViewMarker(name: "api-request-sections"))
                            #endif
                        requestFields.disabled(sending)
                        if let note = endpoint.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }.padding(18)
                }.frame(height: height)
                requestDivider(height: height, available: geometry.size.height)
                APIResponseArea(result: workspace.result(for: endpoint.id), sending: sending,
                                history: workspace.history.runs(for: endpoint.id),
                                selectedRun: Binding(get: { workspace.selectedRunIDs[endpoint.id] }, set: { workspace.selectedRunIDs[endpoint.id] = $0 }),
                                rerun: { run in
                                    workspace.send(endpoint, project: project, environment: model.gitEnvironment,
                                                   compare: run.comparison != nil, snapshot: run.request)
                                }, restore: { workspace.restore($0) },
                                project: project, workspace: workspace, openEnvironment: openEnvironment)
                    .frame(maxHeight: .infinity)
            }
        }
        .onAppear { if section.isEmpty { section = initialSection } }
        .onChange(of: draft.method) { _, _ in if !sections.contains(section) { section = sections[0] } }
    }

    private func requestAddress(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if wide {
                HStack(alignment: .bottom, spacing: 8) {
                    methodField
                    baseURLField.frame(maxWidth: 285)
                    pathField
                    sendButton
                }
            } else {
                baseURLField
                HStack(alignment: .bottom, spacing: 8) {
                    methodField
                    pathField
                    sendButton
                }
            }
            HStack(spacing: 8) {
                Text(requestURL).font(Theme.codeSmall).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(requestURL)
                Spacer(minLength: 0)
                CopyButton(text: requestURL).accessibilityLabel("Copy request URL")
            }
        }.workspaceCard(padding: 12)
    }

    private var methodField: some View {
        WorkspaceFormField(title: APICollection.methods.contains(endpoint.method) ? "Method" : "Protocol") {
            if APICollection.methods.contains(endpoint.method) {
                WorkspaceSelect(title: "HTTP method", selection: $draft.method, options: APICollection.methods,
                                label: { $0 }, height: 33)
                    .frame(width: 97).disabled(sending)
            } else {
                APIMethodBadge(method: endpoint.method).frame(height: 33)
            }
        }
    }

    private var baseURLField: some View {
        WorkspaceFormField(title: draft.method == "GRPC" ? "Server address" : "Base URL") {
            TextField(draft.method == "GRPC" ? "grpc://localhost:9090" : "http://localhost:8080", text: $draft.baseURL)
                .textFieldStyle(.workspace).accessibilityLabel("API base URL").disabled(sending)
        }
    }

    private var pathField: some View {
        WorkspaceFormField(title: draft.method == "GRPC" ? "RPC method" : "Path") {
            TextField(draft.method == "GRPC" ? "package.Service/Method" : "/path?query=value", text: $draft.path)
                .textFieldStyle(.workspace).font(Theme.code)
                .accessibilityLabel("API request path").disabled(sending)
        }
    }

    @ViewBuilder private var sendButton: some View {
        if sending {
            Button("Cancel", systemImage: "stop.fill") { workspace.cancel(endpoint.id) }
                .buttonStyle(WorkspaceButtonStyle(kind: .destructive, compact: true))
                .fixedSize().frame(height: 33)
        } else {
            Button("Send", systemImage: "paperplane.fill") {
                workspace.send(endpoint, project: project, environment: model.gitEnvironment)
            }.buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true)).keyboardShortcut(.return, modifiers: .command)
                .disabled(!draft.validationErrors.isEmpty)
                .help("Send request (⌘Return)").fixedSize().frame(height: 33)
                #if DEBUG
                    .background(DebugViewMarker(name: "api-send"))
                #endif
        }
    }

    /// A short form should not inherit half of a very tall window's unused space.
    /// Keep a compact form on smaller windows and give extra height to the response.
    private func requestHeight(in available: CGFloat) -> CGFloat {
        let preferred: CGFloat = ["Parameters", "Compare"].contains(section) ? 360 : 420
        let minimum = min(210, available * 0.5)
        let maximum = max(minimum, available - min(150, available * 0.35) - 7)
        return min(maximum, max(minimum, resizedRequestHeight ?? min(preferred, available * 0.52)))
    }

    private func requestDivider(height: CGFloat, available: CGFloat) -> some View {
        Rectangle().fill(Theme.hairline).frame(height: 1)
            .overlay { Capsule().fill(.secondary.opacity(0.45)).frame(width: 28, height: 3) }
            .frame(height: 7).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartHeight == nil { dragStartHeight = height }
                    resizedRequestHeight = (dragStartHeight ?? height) + value.translation.height
                    resizedRequestHeight = requestHeight(in: available)
                }
                .onEnded { _ in dragStartHeight = nil })
            .onHover { hovering in
                if hovering { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .accessibilityElement().accessibilityLabel("Resize request and response panes")
            .accessibilityAdjustableAction { direction in
                resizedRequestHeight = height + (direction == .increment ? 40 : -40)
                resizedRequestHeight = requestHeight(in: available)
            }
    }

    @ViewBuilder private var requestFields: some View {
        switch section {
        case "Headers", "Metadata":
            editor($draft.headers, title: section == "Metadata" ? "Request metadata" : "Request headers", hint: "One Name: value header per line")
        case "Operation":
            VStack(alignment: .leading, spacing: 9) {
                WorkspaceFormField(title: "Operation name") {
                    TextField("Optional for a single operation", text: $draft.operationName)
                        .textFieldStyle(.workspace).accessibilityLabel("GraphQL operation name")
                }
                editor($draft.body, title: "GraphQL operation", hint: "Write the GraphQL query or mutation.")
            }
        case "Body", "Message":
            editor($draft.body, title: section == "Message" ? "gRPC message" : "Request body",
                   hint: section == "Message" ? "Enter the protobuf message as JSON." : "Enter the request payload.")
        case "Schema":
            rpcSchema
        case "Variables":
            editor($draft.variables, title: "GraphQL variables", hint: "A JSON object, for example {\"limit\": 10}")
        case "Compare":
            VStack(alignment: .leading, spacing: 8) {
                Text("Send the same request to a second environment and compare response bodies.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("Second base URL", text: $draft.comparisonBaseURL).textFieldStyle(.workspace).accessibilityLabel("Comparison base URL")
                    Button("Compare responses") { workspace.send(endpoint, project: project, environment: model.gitEnvironment, compare: true) }
                        .disabled(!draft.validationErrors.isEmpty || { var other = draft; other.baseURL = draft.comparisonBaseURL; return !other.validationErrors.isEmpty }())
                }
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                if !draft.pathParameterNames.isEmpty {
                    Text("Path parameters").font(.caption).foregroundStyle(.secondary)
                    ForEach(draft.pathParameterNames, id: \.self) { name in
                        HStack {
                            Text(name).font(.system(size: 12, design: .monospaced)).frame(width: 90, alignment: .leading)
                            TextField("Required", text: Binding(get: { draft.pathParameters[name] ?? "" }, set: { draft.pathParameters[name] = $0 }))
                                .textFieldStyle(.workspace).accessibilityLabel("Path parameter " + name)
                        }
                    }
                }
                HStack {
                    Text("Query parameters").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Add", systemImage: "plus") { draft.queryParameters.append(.init()) }
                        .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                        .accessibilityLabel("Add query parameter")
                }
                ForEach(Array(draft.queryParameters.indices), id: \.self) { index in
                    HStack {
                        TextField("Name", text: queryField(index, \.name)).textFieldStyle(.workspace)
                            .accessibilityLabel("Query parameter name \(index + 1)")
                        TextField("Value", text: queryField(index, \.value)).textFieldStyle(.workspace)
                            .accessibilityLabel("Query parameter value \(index + 1)")
                        Button {
                            if draft.queryParameters.indices.contains(index) { draft.queryParameters.remove(at: index) }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).accessibilityLabel("Remove query parameter \(index + 1)")
                    }
                }
                if draft.queryParameters.isEmpty { Text("No query parameters").font(.caption).foregroundStyle(.tertiary) }
            }
        }
    }

    private var rpcSchema: some View {
        VStack(alignment: .leading, spacing: 9) {
            WorkspaceFormField(title: "Protocol Buffers file") {
                HStack(spacing: 8) {
                    TextField("Use server reflection", text: $draft.protoFile)
                        .textFieldStyle(.workspace).accessibilityLabel("Project-relative proto file")
                    Button("Choose .proto…") { chooseProto() }
                        .buttonStyle(WorkspaceButtonStyle(compact: true))
                }
            }
            if !draft.protoFile.isEmpty {
                WorkspaceFormField(title: "Import directories") {
                    TextField("One project-relative directory per line", text: $draft.protoImportPaths, axis: .vertical)
                        .lineLimit(2...4).textFieldStyle(.workspace)
                }
            } else {
                Text("Server reflection supplies the schema when no file is selected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chooseProto() {
        let picker = NSOpenPanel()
        picker.directoryURL = project.url
        picker.allowedContentTypes = UTType(filenameExtension: "proto").map { [$0] } ?? []
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let root = project.url.resolvingSymlinksInPath().standardizedFileURL
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), file.pathExtension.lowercased() == "proto" else {
            workspace.requestErrors[endpoint.id] = "Choose a .proto file inside this project."
            return
        }
        draft.protoFile = String(file.path.dropFirst(root.path.count + 1))
        workspace.requestErrors[endpoint.id] = nil
    }

    private func queryField(_ index: Int, _ field: WritableKeyPath<APIRequestDraft.QueryParameter, String>) -> Binding<String> {
        Binding(get: { draft.queryParameters.indices.contains(index) ? draft.queryParameters[index][keyPath: field] : "" }, set: { value in
            var parameters = draft.queryParameters
            guard parameters.indices.contains(index) else { return }
            parameters[index][keyPath: field] = value
            draft.queryParameters = parameters
        })
    }

    private func editor(_ text: Binding<String>, title: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RequestCodeEditor(text: text, label: title)
                .padding(8).frame(minHeight: 100, idealHeight: 120, maxHeight: 180)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline) }
                .accessibilityLabel(title)
            Text(hint).font(.caption).foregroundStyle(.secondary)
            if title == "Request body" || title == "gRPC message", let error = draft.bodyValidationError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct APIResponseArea: View {
    let result: APIWorkspace.RequestResult?
    let sending: Bool
    let history: [APIRequestRun]
    @Binding var selectedRun: UUID?
    var rerun: (APIRequestRun) -> Void
    var restore: (APIRequestRun) -> Void
    let project: Project
    @Bindable var workspace: APIWorkspace
    var openEnvironment: () -> Void
    @State private var section = "Body"
    @State private var inspectedRun: APIRequestRun?

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    responseTitle
                    Spacer(minLength: 8)
                    responseActions
                    responseTabs
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        responseTitle
                        Spacer(minLength: 4)
                        responseActions
                    }
                    responseTabs
                }
            }.padding(.horizontal, 18).padding(.vertical, 10)
            Divider()
            if let result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !result.difference.isEmpty { Label(result.difference, systemImage: "arrow.left.arrow.right").font(.caption).foregroundStyle(.secondary) }
                        HStack(spacing: 4) {
                            Text(selectedRun == nil ? "Latest response" : "Earlier response · saved request")
                            Text("·")
                            Text(result.date, format: .dateTime.hour().minute().second())
                            Spacer()
                        }.font(.caption).foregroundStyle(.secondary)
                        APIResponseCard(response: result.primary, target: result.target, section: section,
                                        project: project, workspace: workspace, openEnvironment: openEnvironment)
                        if let comparison = result.comparison {
                            APIResponseCard(response: comparison, target: result.comparisonTarget ?? "", section: section,
                                            project: project, workspace: workspace, openEnvironment: openEnvironment)
                        }
                    }.padding(16)
                }
                #if DEBUG
                    .background(DebugViewMarker(name: !result.primary.isFailure ? "api-response-ok" : "api-response"))
                #endif
            } else {
                VStack(spacing: 8) {
                    Image(systemName: sending ? "arrow.up.arrow.down" : "tray").font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
                    Text(sending ? "Waiting for a response" : "Send a request to see the response").font(.system(size: 13, weight: .medium))
                    Text(sending ? "You can cancel or switch to another request." : "Status, timing, headers and body will appear here.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(Theme.canvas)
            .popover(item: $inspectedRun) { run in
                APIRequestSnapshotView(run: run, canRestore: !sending) {
                    restore(run); inspectedRun = nil
                }.frame(width: 540, height: 500)
            }
    }
    private var responseTitle: some View {
        HStack(spacing: 7) {
            Text("Response").font(.system(size: 15, weight: .semibold))
            if sending {
                ProgressView().controlSize(.mini)
                Text("Sending…").font(.caption).foregroundStyle(.secondary)
            }
        }.fixedSize()
    }

    private var responseTabs: some View {
        WorkspaceTabPicker("Response section", selection: $section, options: ["Body", "Headers", "Raw"], fillsWidth: false)
    }

    private var responseActions: some View {
        HStack(spacing: 4) {
            if !history.isEmpty {
                Menu {
                    Button("Latest response") { selectedRun = nil }
                    Divider()
                    ForEach(history) { run in
                        Button { selectedRun = run.id } label: {
                            let title = run.date.formatted(date: .abbreviated, time: .standard) + " · " + run.request.method + " " + run.request.resolvedPath + " · " + run.primary.status
                            if selectedRun == run.id { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                    }
                } label: {
                    Label("History (\(history.count))", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 7).frame(height: 30).labelStyle(.titleAndIcon)
                }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Response history")
            }
            if let result {
                Button("View saved request", systemImage: "doc.text.magnifyingglass") { inspectedRun = result }
                    .help("View the saved request")
                Button("Rerun saved request", systemImage: "arrow.clockwise") { rerun(result) }
                    .disabled(sending || !result.request.validationErrors.isEmpty)
                    .help("Rerun this request snapshot")
            }
        }.labelStyle(.iconOnly).buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true)).fixedSize()
    }

}

private struct APIResponseCard: View {
    let response: APIResponsePreview
    let target: String
    let section: String
    let project: Project
    @Bindable var workspace: APIWorkspace
    var openEnvironment: () -> Void
    private var text: String {
        switch section {
        case "Headers": response.headers.isEmpty ? "No response headers." : response.headers
        case "Raw": response.raw
        default: response.body.isEmpty ? "Empty response body." : response.body
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WorkspaceStatusBadge(title: response.status,
                    symbol: response.isFailure ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                    tint: response.isFailure ? Theme.deletion : Theme.addition)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(response.bodyBytes), countStyle: .file) + " body").font(.caption).foregroundStyle(.secondary)
                CopyButton(text: section == "Headers" ? response.headers : section == "Raw" ? response.raw : response.body)
                    .accessibilityLabel("Copy response " + section.lowercased())
            }
            Text(target).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if response.isConnectionFailure {
                APIConnectionRecovery(project: project, target: target, workspace: workspace, openEnvironment: openEnvironment)
            }
            Divider()
            SelectableMessageText(text, markdown: false, font: .monospacedSystemFont(ofSize: 12, weight: .regular), lineSpacing: 2)
                .accessibilityLabel("API response " + section.lowercased())
        }.workspaceCard(padding: 13)
    }
}

private struct APIConnectionRecovery: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let target: String
    @Bindable var workspace: APIWorkspace
    var openEnvironment: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Check the server address and whether the project is running.").font(.caption).foregroundStyle(.secondary)
            if !(project.apiCollection?.composeFiles ?? []).isEmpty {
                HStack {
                    if APICollection.isLocalTarget(target) {
                        Button("Start project", systemImage: "play.fill") { compose(["up", "--build", "-d"]) }
                    }
                    Button("View logs", systemImage: "text.alignleft") { compose(["logs", "--tail", "40", "--no-color"]) }
                    Button("Project setup") { openEnvironment() }
                    if workspace.busy { ProgressView().controlSize(.mini) }
                }.disabled(workspace.busy)
            } else if project.apiCollection?.startupNote != nil {
                Button("View project setup") { openEnvironment() }
            }
        }
    }

    private func compose(_ action: [String]) {
        openEnvironment()
        Task { await workspace.compose(action, project: project, environment: model.gitEnvironment) }
    }
}

private struct APIRequestSnapshotView: View {
    let run: APIRequestRun
    let canRestore: Bool
    var restore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Saved request").font(.headline)
                Spacer()
                Button("Restore to editor", systemImage: "arrow.uturn.backward") { restore() }.disabled(!canRestore)
            }
            Text(run.date, format: .dateTime.month().day().hour().minute().second()).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    field("Method and URL", run.request.method + " " + run.target)
                    field("Headers", run.request.headers.isEmpty ? "No headers" : run.request.headers)
                    field(run.request.method == "GRAPHQL" ? "Operation" : "Body", run.request.body.isEmpty ? "Empty body" : run.request.body)
                    if run.request.method == "GRAPHQL" {
                        if !run.request.operationName.isEmpty { field("Operation name", run.request.operationName) }
                        field("Variables", run.request.variables)
                    }
                    if run.request.method == "GRPC" {
                        field("Schema", run.request.protoFile.isEmpty ? "Server reflection" : run.request.protoFile)
                        if !run.request.protoImportPaths.isEmpty { field("Import directories", run.request.protoImportPaths) }
                    }
                    if run.comparison != nil { field("Comparison destination", run.request.requestURL(base: run.request.comparisonBaseURL)) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(18)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: value).accessibilityLabel("Copy saved request " + title.lowercased())
            }
            SelectableMessageText(value, markdown: false, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                .accessibilityLabel("Saved request " + title.lowercased())
        }
    }
}

private struct APIMethodBadge: View {
    let method: String
    private var color: Color {
        switch method {
        case "GET": .green
        case "POST": .blue
        case "DELETE": .red
        case "PUT", "PATCH": .orange
        default: .purple
        }
    }
    var body: some View {
        Text(method == "GRAPHQL" ? "GraphQL" : method == "GRPC" ? "gRPC" : method)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(color).padding(.horizontal, 6).padding(.vertical, 4)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
    }
}
