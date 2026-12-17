import MarikaCore
import SwiftUI

struct ReleaseCenterView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var workflow = "macOS checks"
    @State private var tag = ""
    @State private var candidate: ReleaseCandidate?
    @State private var published: URL?
    @State private var error: String?
    @State private var busy = false
    @State private var confirmPublish = false

    private var service: ReleaseCenter { ReleaseCenter(root: project.url, environment: model.gitEnvironment) }
    private var tickets: [SpaceTicket] {
        model.workspace.spaces.flatMap(\.tickets).filter { $0.projectID == project.id && !$0.archived }
    }
    private var notes: String { model.project(id: project.id)?.releaseNotesDraft ?? "" }
    private var savedDraft: PreparedRelease? { model.project(id: project.id)?.preparedRelease }
    private var prepared: PreparedRelease? {
        guard let savedDraft, savedDraft.tag == tag, savedDraft.workflow == workflow,
              savedDraft.matchesNotes(notes) else { return nil }
        return savedDraft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Release Center", systemImage: "shippingbox").font(.headline)
                Spacer()
                Button("Check candidate") { refresh() }.disabled(busy)
                if busy { ProgressView().controlSize(.small) }
            }
            HStack {
                TextField("GitHub Actions workflow", text: $workflow).textFieldStyle(.workspace)
                TextField("Version tag, e.g. v0.3.0", text: $tag).textFieldStyle(.workspace)
            }.disabled(busy)
            if let candidate {
                HStack {
                    Text(candidate.repository).font(.callout)
                    Text(candidate.commit).font(.caption.monospaced()).textSelection(.enabled)
                    Spacer()
                    if let url = candidate.runURL { Link("Open CI run", destination: url) }
                }
                Label(candidate.ready ? "Ready to prepare the verified archive" :
                        (candidate.clean ? "Waiting for passing release checks" : "Candidate checkout contains uncommitted files"),
                      systemImage: candidate.ready ? "checkmark.circle" : "exclamationmark.circle")
                ForEach(candidate.checks) { check in
                    HStack {
                        Text(check.name)
                        Spacer()
                        Text(check.conclusion ?? check.status).foregroundStyle(.secondary)
                    }.font(.caption)
                }
            }
            ForEach(tickets.filter { $0.priority == .urgent && $0.status != .done }, id: \.id) { ticket in
                Button("Urgent ticket \(ticket.key) · \(ticket.displayTitle)") { model.openTicket(ticket.id) }
                    .font(.caption)
            }
            HStack {
                Text("Release notes").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Draft from completed tickets") {
                    let rows = tickets.filter { $0.status == .done }.map { "- \($0.key) \($0.displayTitle)" }
                    model.updateProject(project.id) { $0.releaseNotesDraft = "## What’s new\n\n" + rows.joined(separator: "\n") }
                }.disabled(busy || !notes.isEmpty)
            }
            TextEditor(text: Binding(get: { notes }, set: { value in
                model.updateProject(project.id) { $0.releaseNotesDraft = value }
            })).font(.callout).frame(minHeight: 85)
                .disabled(busy)
                .accessibilityLabel("Release notes")
            HStack {
                Button("Prepare GitHub draft") { prepareDraft() }
                    .disabled(busy || candidate?.ready != true || tag.isEmpty || notes.isEmpty || prepared != nil)
                if let prepared {
                    Link("Review draft on GitHub", destination: prepared.url)
                    Button("Publish preview…") { confirmPublish = true }.disabled(busy)
                }
                if let published { Link("Open published release", destination: published) }
            }
            if let savedDraft, prepared == nil {
                Link("Open existing GitHub draft for \(savedDraft.tag)", destination: savedDraft.url).font(.caption)
            }
            if let prepared { Text("SHA-256 \(prepared.checksum)").font(.caption.monospaced()).textSelection(.enabled) }
            if let error { Text(error).font(.callout).foregroundStyle(Theme.attention).textSelection(.enabled) }
        }
        .workspaceCard()
        .onAppear {
            guard tag.isEmpty, let savedDraft else { return }
            workflow = savedDraft.workflow
            tag = savedDraft.tag
        }
        .onChange(of: workflow) { _, _ in candidate = nil }
        .confirmationDialog("Publish this developer preview?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish \(tag)") { publishPreview() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("GitHub will publish the reviewed draft and tag the verified commit.")
        }
    }

    private func refresh() {
        let workflow = workflow
        perform {
            let checked = try await service.inspect(workflow: workflow)
            guard self.workflow == workflow else { return }
            candidate = checked
        }
    }

    private func prepareDraft() {
        guard let candidate else { return }
        let workflow = workflow, tag = tag, notes = notes
        perform {
            let draft = try await service.prepare(candidate, workflow: workflow, tag: tag, notes: notes)
            model.updateProject(project.id) { $0.preparedRelease = draft }
            guard await model.save() else {
                throw AgentError.launchFailed("GitHub created the draft, but Marika could not save its review details.")
            }
        }
    }

    private func publishPreview() {
        guard let prepared else { return }
        let workflow = workflow
        perform {
            published = try await service.publish(prepared, workflow: workflow)
            model.updateProject(project.id) { $0.preparedRelease = nil }
            _ = await model.save()
        }
    }

    private func perform(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }
}
