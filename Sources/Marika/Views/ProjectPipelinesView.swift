import MarikaCore
import SwiftUI

struct ProjectPipelinesView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var jobs: [PipelineJob] = []
    @State private var selection = ""
    @State private var image = "catthehacker/ubuntu:act-latest"
    @State private var selectedRun: UUID?
    @State private var error: String?
    @State private var refresh = 0
    @State private var loading = true
    @State private var starter = "Swift"
    @State private var previewing = false
    @State private var showsToolAgent = false
    @State private var agentPrompt = ""
    @State private var compactWorkflowExpanded = false
    private var runner: ProjectPipelineRunner? { model.projectRuntimeTools[project.id]?.pipeline }
    private var job: PipelineJob? { jobs.first { $0.id == selection } }
    private var history: [PipelineResult] { project.pipelineRuns ?? [] }
    private var result: PipelineResult? { runner?.active ?? history.first { $0.id == selectedRun } ?? history.last }

    private var agentTarget: ToolAgentTarget? {
        let visibleRun = selectedRun == nil ? result.flatMap { $0.jobID == job?.id ? $0 : nil } : result
        let targetJob = visibleRun.flatMap { run in jobs.first { $0.id == run.jobID } } ?? job
        guard let targetJob else { return nil }
        return .pipeline(job: targetJob, failure: visibleRun, image: visibleRun?.image ?? image)
    }

    var body: some View {
        ToolAgentLayout(project: project, kind: .pipelines, target: agentTarget, isOpen: showsToolAgent,
                        initialPrompt: agentPrompt, close: closeToolAgent) {
            pipeline
        }
        .onChange(of: history.last?.id) { _, _ in
            if let run = history.last, run.agentSessionID != nil { selectedRun = run.id }
        }
    }

    private func closeToolAgent() {
        showsToolAgent = false
        agentPrompt = ""
    }

    private var pipeline: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.red).textSelection(.enabled).workspaceCard(padding: 12)
                    }
                    let outputHeight = min(440, max(255, geometry.size.height - 220))
                    if jobs.isEmpty && !loading && history.isEmpty && runner?.active == nil {
                        setup
                    } else if geometry.size.width >= 800 {
                        HStack(alignment: .top, spacing: 18) {
                            controls.frame(width: 270)
                            selectedRunView(outputHeight: outputHeight)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            compactConfiguration
                            selectedRunView(outputHeight: 300)
                            if !history.isEmpty { savedRuns }
                        }
                    }
                }.frame(maxWidth: 1120, alignment: .leading)
                    .padding(24).frame(maxWidth: .infinity)
            }
        }
        .background(Theme.canvas)
        .task(id: refresh) {
            loading = true
            defer { loading = false }
            do {
                jobs = try await PipelineDiscovery.jobs(at: project.url)
                if !jobs.contains(where: { $0.id == selection }) { selection = jobs.first?.id ?? "" }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private var workflowFolder: URL { project.url.appendingPathComponent(".github/workflows", isDirectory: true) }
    private var starterFile: URL { workflowFolder.appendingPathComponent("marika-\(starter.lowercased()).yml") }
    private var yaml: String {
        let steps = starter == "Swift" ? "swift test" : "npm ci && npm test"
        return """
        name: \(starter) tests
        on: workflow_dispatch
        permissions:
          contents: read
        jobs:
          test:
            runs-on: ubuntu-latest
            steps:
              - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
              - run: \(steps)

        """
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up a workflow").font(.title3.bold())
            Text("Marika looks for GitHub Actions YAML files in this folder.").foregroundStyle(.secondary)
            Text(workflowFolder.path).font(.callout.monospaced()).textSelection(.enabled)
            HStack {
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.open(FileManager.default.fileExists(atPath: workflowFolder.path) ? workflowFolder : project.url)
                }
                Button("Rescan") { refresh += 1 }
            }.buttonStyle(WorkspaceButtonStyle(compact: true))
            Divider()
            WorkspaceSelect(title: "Starter", selection: $starter, options: ["Swift", "Node"], label: { $0 + " tests" })
            if previewing {
                Text(starterFile.lastPathComponent).font(.headline)
                Text(yaml).font(.callout.monospaced()).textSelection(.enabled)
                Text("Creates a local file only. Runs are manual.").foregroundStyle(.secondary)
                HStack {
                    Button("Cancel") { previewing = false }.buttonStyle(WorkspaceButtonStyle())
                    Button("Create workflow") { createStarter() }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                }
            } else {
                Button("Preview starter") { previewing = true }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
            }
        }.frame(maxWidth: 580, alignment: .leading).workspaceCard(padding: 20).frame(maxWidth: .infinity)
    }

    private func createStarter() {
        do {
            for directory in [workflowFolder.deletingLastPathComponent(), workflowFolder] {
                guard (try? FileManager.default.destinationOfSymbolicLink(atPath: directory.path)) == nil else {
                    throw AgentError.launchFailed("Choose a project with a local workflow folder.")
                }
                if !FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                }
            }
            try Data(yaml.utf8).write(to: starterFile, options: .withoutOverwriting)
            previewing = false
            refresh += 1
        } catch { self.error = error.localizedDescription }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pipelines").font(Theme.displayTitle).foregroundStyle(Theme.ink)
                Text("Run workflows and review output for " + project.name + ".")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            ToolAgentButton(kind: .pipelines, isOpen: showsToolAgent) {
                if showsToolAgent { closeToolAgent() } else { showsToolAgent = true }
            }
            Button("Reload workflows", systemImage: "arrow.clockwise") { refresh += 1 }
                .labelStyle(.iconOnly).buttonStyle(WorkspaceButtonStyle(kind: .secondary, compact: true))
                .help("Reload workflows").disabled(loading)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            configuration
            if !history.isEmpty { savedRuns }
        }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Workflow").font(.system(size: 14, weight: .semibold))
            configurationFields
        }.frame(maxWidth: .infinity, alignment: .leading).workspaceCard(padding: 15)
    }

    @ViewBuilder private var compactConfiguration: some View {
        if result != nil, runner?.active == nil, !loading, !jobs.isEmpty {
            DisclosureGroup(isExpanded: $compactWorkflowExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    configurationFields
                }.padding(.top, 12)
            } label: {
                HStack(spacing: 8) {
                    Text("Workflow").font(.system(size: 14, weight: .semibold))
                    if let job {
                        Text(job.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }.workspaceCard(padding: 13)
        } else {
            configuration
        }
    }

    @ViewBuilder private var configurationFields: some View {
        if loading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading workflows…").font(.caption).foregroundStyle(.secondary)
            }
        } else if jobs.isEmpty {
            Text("Add a workflow under .github/workflows to run a job here.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            WorkspaceSelect(title: "Job", selection: $selection, options: jobs.map(\.id), label: { id in
                guard let job = jobs.first(where: { $0.id == id }) else { return "Choose a workflow" }
                return job.workflow.isEmpty ? "Swift package" : "\(URL(fileURLWithPath: job.workflow).lastPathComponent) · \(job.title) · \(job.event)"
            }, symbol: "arrow.triangle.branch", tint: Theme.action, height: 34)
            .onChange(of: selection) { _, _ in selectedRun = nil }
            if let job {
                if !job.workflow.isEmpty {
                    Text("Docker · " + job.runner)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text("Local Mac").font(.caption).foregroundStyle(.secondary)
                }
                if let reason = job.reason {
                    Label(reason, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                } else if !job.workflow.isEmpty {
                    WorkspaceFormField(title: "Docker runner image") {
                        TextField("Docker runner image", text: $image).textFieldStyle(.workspace)
                    }
                }
                if runner?.active != nil {
                    Button("Stop run", systemImage: "stop.fill") { runner?.stop() }
                        .buttonStyle(WorkspaceButtonStyle(kind: .destructive, compact: true))
                } else {
                    Button("Run pipeline", systemImage: "play.fill") {
                        selectedRun = nil
                        model.runPipeline(job, project: project, image: image)
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                    .disabled(job.reason != nil || (!job.workflow.isEmpty && image.isEmpty))
                }
            }
        }
    }

    private var savedRuns: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Saved runs").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 6)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(history.reversed()) { run in
                        let status = appearance(run.status)
                        WorkspaceRunRow(title: run.title, subtitle: run.status + " · " + run.date.formatted(date: .omitted, time: .shortened),
                                        symbol: status.symbol, tint: status.tint, selected: result?.id == run.id) {
                            selectedRun = run.id
                        }
                        #if DEBUG
                        .background(DebugViewMarker(name: "pipeline-saved-run-" + run.id.uuidString))
                        #endif
                    }
                }
            }
            .frame(height: min(230, CGFloat(history.count) * 48))
            .disabled(runner?.active != nil)
        }.frame(maxWidth: .infinity, alignment: .leading).workspaceCard(padding: 10)
    }

    @ViewBuilder private func selectedRunView(outputHeight: CGFloat) -> some View {
        if let result {
            let active = runner?.active != nil
            let status = appearance(result.status, active: active)
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(result.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                        Text(result.runner + (result.agentSessionID == nil ? "" : " · Agent worktree") + " · " + result.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    WorkspaceStatusBadge(title: result.status, symbol: status.symbol, tint: status.tint)
                }
                if active {
                    WorkTiming(start: result.date, last: runner?.lastOutputAt)
                    Text("This job runs locally. You can switch views while Marika stays open.").font(.caption).foregroundStyle(.secondary)
                }
                if !active {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { resultActions(result, failed: result.status.hasPrefix("Failed")) }
                        VStack(alignment: .leading, spacing: 6) { resultActions(result, failed: result.status.hasPrefix("Failed")) }
                    }
                }
                WorkspaceRunOutput(output: result.log, emptyMessage: active ? "Waiting for output…" : "No output")
                    .id(result.id).frame(height: outputHeight)
                    #if DEBUG
                    .background(DebugViewMarker(name: "pipeline-output-" + result.id.uuidString))
                    #endif
            }.frame(maxWidth: .infinity, alignment: .leading).workspaceCard(padding: 16)
        } else {
            ContentUnavailableView("No pipeline runs", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("Run a workflow to see its output here."))
                .frame(maxWidth: .infinity, minHeight: 250).workspaceCard(padding: 16)
        }
    }

    private func appearance(_ status: String, active: Bool = false) -> (symbol: String, tint: Color) {
        if active { return ("clock", Theme.action) }
        if status.hasPrefix("Failed") { return ("xmark.circle.fill", Theme.deletion) }
        if status.hasPrefix("Passed") { return ("checkmark.circle.fill", Theme.addition) }
        return ("stop.circle", .secondary)
    }

    @ViewBuilder private func resultActions(_ result: PipelineResult, failed: Bool) -> some View {
        if let savedJob = jobs.first(where: { $0.id == result.jobID }), savedJob.reason == nil {
            Button(result.agentSessionID == nil ? "Run again" : "Run in project", systemImage: "arrow.clockwise") {
                selectedRun = nil
                selection = savedJob.id
                if let savedImage = result.image { image = savedImage }
                model.runPipeline(savedJob, project: project, image: image)
            }.buttonStyle(WorkspaceButtonStyle(compact: true))
        }
        if failed, jobs.contains(where: { $0.id == result.jobID }) {
            Button("Ask agent about failure", systemImage: "sparkles") {
                selectedRun = result.id
                agentPrompt = "Explain why this run failed and suggest a fix."
                showsToolAgent = true
            }.buttonStyle(WorkspaceButtonStyle(compact: true))
            #if DEBUG
            .background(DebugViewMarker(name: "tool-agent-pipeline-failure"))
            #endif
        }
    }
}
