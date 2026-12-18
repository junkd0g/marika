import AppKit
import MarikaCore
import SwiftUI

struct ProjectGitHostingView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @Bindable var workspace: GitHostingWorkspace
    @State private var createKind = HostingItemKind.pullRequest
    @State private var width: CGFloat = 900
    @State private var showsCreate = false
    @State private var showsAccount = false
    @State private var comment = ""
    @State private var confirmComment = false
    @State private var token = ""
    @State private var accountError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(workspace.provider.rawValue).font(.title2.bold())
                Spacer()
                Button("Account…", systemImage: "person.crop.circle") { showsAccount = true }.buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await workspace.refresh() } }
                    .labelStyle(.iconOnly).buttonStyle(WorkspaceButtonStyle(compact: true)).disabled(workspace.busy)
                Menu("Create", systemImage: "plus") {
                    Button("Pull request…") { createKind = .pullRequest; showsCreate = true }
                    if workspace.provider.supportsIssues { Button("Issue…") { createKind = .issue; showsCreate = true } }
                }.menuStyle(.borderlessButton).fixedSize().workspaceControl(height: 30).disabled(workspace.repository == nil || workspace.busy)
            }
            ViewThatFits(in: .horizontal) {
                HStack { provider; remote.frame(minWidth: 170); kind }
                VStack(alignment: .leading) { remote; HStack { provider; kind } }
            }.disabled(workspace.busy)
            if let error = workspace.error { Text(error).foregroundStyle(Theme.attention).textSelection(.enabled).font(.callout) }
            if workspace.busy { ProgressView().controlSize(.small) }
            if width < 720 {
                Picker("Select item", selection: $workspace.selectedID) {
                    Text("Select an item").tag(nil as String?)
                    ForEach(workspace.items) { item in Text("#\(item.number)  \(item.title)").tag(Optional(item.id)) }
                }.labelsHidden().frame(maxWidth: .infinity)
                requestDetails
                pagination
            } else {
                HSplitView {
                VStack {
                    List(workspace.items, selection: $workspace.selectedID) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("#\(item.number)  \(item.title)").lineLimit(2)
                            Text(item.author + " · " + item.state).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 5).tag(item.id)
                    }.overlay { if workspace.items.isEmpty && !workspace.busy { Text("No items on this page.").foregroundStyle(.secondary) } }
                    pagination
                }.frame(minWidth: 190, idealWidth: 250)
                requestDetails
                }
            }
        }.padding(16).background(Theme.canvas)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .task {
                guard project.runtime == nil else { workspace.error = "Git Hosting uses local CLI accounts. For a remote project, use its host's terminal."; return }
                if workspace.remote.isEmpty { await workspace.detect() }; await workspace.refresh()
            }
            .onChange(of: workspace.selectedID) { _, _ in workspace.detail = ""; comment = "" }
            .sheet(isPresented: $showsCreate) {
                if let repo = workspace.repository { HostedItemEditor(repo: repo, kind: createKind, service: workspace.service) { Task { await workspace.refresh() } } }
            }
            .sheet(isPresented: $showsAccount, onDismiss: { token = ""; accountError = nil }) { account }
            .confirmationDialog("Post this comment to \(workspace.provider.rawValue)?", isPresented: $confirmComment) {
                Button("Post comment") {
                    guard let repo = workspace.repository, let item = workspace.selected else { return }
                    workspace.busy = true
                    Task { do { try await workspace.service.comment(repo, item: item, text: comment); comment = ""; workspace.error = nil } catch { workspace.error = error.localizedDescription }; workspace.busy = false }
                }
            }
            #if DEBUG
            .background(DebugViewMarker(name: "hosting-workspace"))
            #endif
    }
    private var pagination: some View {
        HStack {
                        Button("Previous") { workspace.page -= 1; Task { await workspace.refresh() } }.disabled(workspace.page <= 1 || workspace.busy)
                        Text("Page \(workspace.page)").font(.caption)
                        Button("Next") { workspace.page += 1; Task { await workspace.refresh() } }.disabled(!workspace.hasMore || workspace.busy)
                    }.padding(.bottom, 8)
    }

    @ViewBuilder private var requestDetails: some View {
        if let item = workspace.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title).font(.headline).textSelection(.enabled)
                    if let source = item.sourceBranch, let target = item.targetBranch { Text(source + " → " + target).font(.caption.monospaced()).textSelection(.enabled) }
                    HStack {
                        if let url = item.url { Link("Open on host", destination: url) }
                        Button("Use in Chat") { Task { await model.useHostedItem(item, project: project) } }
                        if item.kind == .pullRequest { Button("Show diff") { Task { await workspace.loadDiff() } }.buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true)).disabled(workspace.busy) }
                    }
                    Text(item.body.isEmpty ? "No description." : item.body).textSelection(.enabled)
                    if !workspace.detail.isEmpty { ScrollView(.horizontal) { Text(workspace.detail).font(Theme.codeSmall).textSelection(.enabled) } }
                    Divider()
                    TextField("Add a comment", text: $comment, axis: .vertical).lineLimit(3...8).textFieldStyle(.workspace)
                    Button("Post comment…") { confirmComment = true }.disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || workspace.busy)
                }.padding(16)
            }.frame(minWidth: 250)
        } else { ContentUnavailableView("Choose an item", systemImage: "arrow.triangle.branch").frame(minWidth: 250) }
    }

    private var provider: some View {
        WorkspaceChoicePicker(title: "Provider", selection: Binding(get: { workspace.provider }, set: { workspace.provider = $0; invalidateRepository() }), options: GitHostingProvider.allCases, label: \.rawValue).frame(maxWidth: 220)
    }
    private var remote: some View { TextField("Repository remote", text: Binding(get: { workspace.remote }, set: { workspace.remote = $0; invalidateRepository() })).textFieldStyle(.workspace).onSubmit { workspace.page = 1; Task { await workspace.refresh() } } }
    private func invalidateRepository() { workspace.repository = nil; workspace.items = []; workspace.selectedID = nil; workspace.page = 1 }
    private var kind: some View {
        WorkspaceChoicePicker(title: "Show", selection: $workspace.kind,
                              options: workspace.provider.supportsIssues ? HostingItemKind.allCases : [.pullRequest], label: \.rawValue)
            .frame(maxWidth: 220).onChange(of: workspace.kind) { _, _ in workspace.page = 1; Task { await workspace.refresh() } }
    }
    private var account: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(workspace.provider.rawValue + " account").font(.title2.bold())
            if workspace.provider == .github || workspace.provider == .gitlab {
                Text("Marika uses your installed \(workspace.provider == .github ? "gh" : "glab") CLI and its existing login for this host. Sign in from Terminal, then refresh.")
                Text(workspace.provider == .github ? "gh auth login --hostname \(workspace.repository?.host ?? "github.com")" : "glab auth login --hostname \(workspace.repository?.host ?? "gitlab.com")").font(.body.monospaced()).textSelection(.enabled)
            } else {
                Text("Use an API token with repository read/write access. It is saved only in macOS Keychain for this host.")
                SecureField("API token", text: $token).textFieldStyle(.workspace)
                if let accountError { Text(accountError).foregroundStyle(Theme.attention) }
                HStack {
                    Button("Save token") {
                        guard let repo = workspace.repository else { accountError = "Set a valid repository first."; return }
                        if Keychain.write(token, account: repo.credentialKey) { token = ""; showsAccount = false; Task { await workspace.refresh() } }
                        else { accountError = "Keychain could not save the token." }
                    }.disabled(token.isEmpty)
                    Button("Remove token", role: .destructive) {
                        if let repo = workspace.repository, Keychain.write(nil, account: repo.credentialKey) { showsAccount = false }
                    }
                }
            }
            Button("Done") { showsAccount = false }
        }.padding(24).frame(width: 520)
    }
}

private struct HostedItemEditor: View {
    @Environment(\.dismiss) private var dismiss
    let repo: HostingRepository
    let kind: HostingItemKind
    let service: GitHostingService
    let completed: () -> Void
    @State private var title = ""
    @State private var bodyText = ""
    @State private var source = ""
    @State private var target = "main"
    @State private var draft = true
    @State private var error: String?
    @State private var saving = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .issue ? "Create issue" : "Create pull request").font(.title2.bold())
            Text(repo.host + "/" + repo.path).foregroundStyle(.secondary)
            TextField("Title", text: $title).textFieldStyle(.workspace)
            TextEditor(text: $bodyText).frame(height: 180).border(.secondary.opacity(0.2))
            if kind == .pullRequest {
                HStack { TextField("Source branch", text: $source); TextField("Target branch", text: $target) }.textFieldStyle(.workspace)
                Toggle("Draft", isOn: $draft)
                Text("Push the source branch from Changes before creating the request.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(Theme.attention) }
            HStack { Button("Cancel") { dismiss() }; Spacer(); Button(saving ? "Creating…" : "Create on \(repo.provider.rawValue)") {
                saving = true
                Task { do { _ = try await service.create(repo, kind: kind, title: title, body: bodyText, source: source, target: target, draft: draft); completed(); dismiss() } catch { self.error = error.localizedDescription; saving = false } }
            }.disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        }.padding(22).frame(width: 590)
    }
}
