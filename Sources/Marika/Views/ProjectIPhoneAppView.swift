import AppKit
import MarikaCore
import SwiftUI

struct ProjectIPhoneAppView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @Bindable var workspace: IPhoneAppWorkspace
    @State private var showsCreate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(); controls }
                VStack(alignment: .leading) { heading; controls }
            }
            if project.runtime != nil {
                ContentUnavailableView("Use a local Mac project", systemImage: "desktopcomputer", description: Text("Native iPhone apps build with Xcode on this Mac."))
            } else {
                if let error = workspace.error { Text(error).font(.callout).foregroundStyle(Theme.attention).textSelection(.enabled) }
                if workspace.projects.isEmpty {
                    VStack(spacing: 16) {
                        Spacer()
                        if workspace.refreshing {
                            ProgressView("Looking for Xcode projects…")
                        } else {
                            Image(systemName: "iphone.gen3").font(.largeTitle).foregroundStyle(Theme.action)
                            Text("Start a native iPhone app").font(.title2.bold())
                            Text("Generate a SwiftUI project with local data, model tests and a UI test in " + project.editorURL.lastPathComponent + ".")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 390)
                            Button("Create SwiftUI app…") { showsCreate = true }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                            Button("Open existing project folder…") { model.chooseProject() }.buttonStyle(WorkspaceButtonStyle(kind: .quiet))
                        }
                        Spacer()
                    }.frame(maxWidth: .infinity)
                } else {
                    WorkspaceChoicePicker(title: "Project", selection: $workspace.settings.projectPath, options: workspace.projects.map(\.path)) { $0 }.disabled(workspace.busy || workspace.refreshing)
                    ViewThatFits(in: .horizontal) {
                        HStack { scheme; simulator }
                        VStack { scheme; simulator }
                    }.disabled(workspace.busy || workspace.refreshing)
                    HStack {
                        ForEach(IPhoneBuildAction.allCases, id: \.self) { action in
                            Button(action.rawValue) { run(action) }.disabled(workspace.settings.scheme.isEmpty || workspace.settings.simulatorID.isEmpty || workspace.busy || workspace.refreshing)
                        }
                        if workspace.busy { ProgressView().controlSize(.small); Button("Cancel") { workspace.operation?.cancel() } }
                        Spacer(minLength: 0)
                    }
                    if workspace.busy { Text(workspace.progress).foregroundStyle(.secondary) }
                    if let result = workspace.result {
                        HStack {
                            Label(result.succeeded ? "Succeeded" : "Failed", systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(result.succeeded ? Color.green : Theme.attention)
                            Spacer()
                            if let path = result.resultPath { Button("Test results") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
                            if let path = result.appPath { Button("Reveal app") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
                        }
                        ForEach(Array(result.diagnostics.prefix(8))) { item in
                            Button {
                                Task { await model.editor(for: project).navigate(to: item.path, line: item.line, column: 1); model.openProject(project, tab: .code) }
                            } label: {
                                Text("\(URL(fileURLWithPath: item.path).lastPathComponent):\(item.line) · \(item.message)")
                                    .font(.caption).foregroundStyle(item.severity == "error" ? Theme.attention : Theme.ink)
                            }.buttonStyle(.plain)
                        }
                        IPhoneBuildOutput(text: result.output).padding(12)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Build → Run → Inspect").font(.headline)
                            Text("Build & Run installs your app on the selected iPhone simulator and opens its screen in Devices. Test runs the scheme’s tests and saves an Xcode result bundle.")
                            Text("Agents can build in their own worktrees. Test and run require you to share the selected simulator in Devices.")
                        }.foregroundStyle(.secondary).padding(.top, 12)
                        Spacer()
                    }
                }
                HStack {
                    Text(workspace.toolchain.isEmpty ? "Full Xcode and an iOS simulator runtime are required." : workspace.toolchain.replacingOccurrences(of: "\n", with: " · ")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("Simulator builds need no signing account.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Theme.canvas)
            .task { if project.runtime == nil { await workspace.refresh() } }
            .onChange(of: workspace.settings) { _, value in model.updateProject(project.id) { $0.iPhoneApp = value } }
            .onChange(of: workspace.settings.projectPath) { _, _ in Task { do { try await workspace.loadSchemes() } catch { workspace.error = error.localizedDescription } } }
            .sheet(isPresented: $showsCreate) { IPhoneAppCreationView(workspace: workspace) }
            #if DEBUG
            .background(DebugViewMarker(name: "iphone-app-workspace"))
            #endif
    }

    private var heading: some View { VStack(alignment: .leading, spacing: 3) { Text("iPhone App").font(.title2.bold()); Text("Native Swift · SwiftUI · Xcode").foregroundStyle(.secondary) } }
    private var controls: some View {
        HStack {
            if !workspace.projects.isEmpty {
                Button("New app…") { showsCreate = true }.disabled(workspace.busy || project.runtime != nil)
                Button("Open in Xcode") { NSWorkspace.shared.open(project.editorURL.appendingPathComponent(workspace.settings.projectPath)) }
                    .disabled(workspace.settings.projectPath.isEmpty)
            }
            Button { Task { await workspace.refresh() } } label: { Image(systemName: "arrow.clockwise") }.disabled(workspace.busy || workspace.refreshing)
        }
    }
    private var scheme: some View { WorkspaceChoicePicker(title: "Scheme", selection: $workspace.settings.scheme, options: workspace.schemes) { $0 } }
    private var simulator: some View { WorkspaceChoicePicker(title: "iPhone", selection: $workspace.settings.simulatorID, options: workspace.simulators.map(\.identifier)) { id in workspace.simulators.first { $0.identifier == id }.map { $0.name + " · " + $0.runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "") } ?? "Install an iOS simulator in Xcode" } }
    private func run(_ action: IPhoneBuildAction) {
        let id = workspace.settings.simulatorID
        Task {
            do {
                let result = try await workspace.perform(action)
                if result.succeeded, action == .run { await model.showIPhoneSimulator(id, project: project) }
            } catch {}
        }
    }
}

/// Native text layout keeps long Xcode command lines readable without creating a huge SwiftUI text surface.
private struct IPhoneBuildOutput: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let editor = NSTextView()
        editor.isEditable = false
        editor.isSelectable = true
        editor.isRichText = false
        editor.importsGraphics = false
        editor.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        editor.textColor = .labelColor
        editor.drawsBackground = false
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.setAccessibilityLabel("Xcode build output")
        let scroll = NSScrollView()
        scroll.documentView = editor
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        if editor.string != text {
            editor.string = text
            editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }
}

private struct IPhoneAppCreationView: View {
    @Environment(\.dismiss) private var dismiss
    let workspace: IPhoneAppWorkspace
    @State private var name = "MyApp"
    @State private var bundleID = "com.example.MyApp"
    @State private var error: String?
    @State private var creating = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create a native iPhone app").font(.title2.bold())
            Text("Adds a new subfolder to this project. Includes SwiftUI source, an Xcode scheme, model tests and a UI test.").foregroundStyle(.secondary)
            TextField("App name", text: $name).textFieldStyle(.workspace)
            TextField("Bundle identifier", text: $bundleID).textFieldStyle(.workspace)
            if let error { Text(error).foregroundStyle(Theme.attention) }
            HStack { Spacer(); Button("Cancel") { dismiss() }; Button(creating ? "Creating…" : "Create app") {
                creating = true
                Task { do { try await workspace.create(name: name, bundleID: bundleID); dismiss() } catch { self.error = error.localizedDescription; creating = false } }
            }.buttonStyle(.borderedProminent).disabled(creating) }
        }.padding(24).frame(width: 480)
    }
}
