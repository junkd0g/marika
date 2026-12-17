import AppKit
import MarikaCore
import SwiftUI

struct TicketPullRequestView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TicketPullRequestDraft
    @State private var target: String
    @State private var title: String
    @State private var bodyText: String
    @State private var checkingBranch = false
    @State private var publishing = false
    @State private var error: String?
    @State private var published: TicketPullRequest?
    @State private var copied = false

    init(draft: TicketPullRequestDraft) {
        _draft = State(initialValue: draft)
        _target = State(initialValue: draft.branch.target)
        _title = State(initialValue: draft.text.title)
        _bodyText = State(initialValue: draft.text.body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Draft pull request").font(.title2.weight(.semibold))
            Text(draft.repository.host + "/" + draft.repository.path)
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if let published {
                if let url = published.url { Link("Open draft PR #\(published.number)", destination: url) }
                else { Label("Draft PR #\(published.number) created", systemImage: "checkmark.circle.fill") }
            } else {
                form.disabled(publishing)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.attention)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button(published == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(publishing)
                    .background(SpaceContentMarker(name: "ticket-pr-close"))
                Spacer()
                if published == nil {
                    Button(copied ? "Copied" : "Copy draft") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(title + "\n\n" + bodyText, forType: .string)
                    }.disabled(publishing)
                }
                if published == nil, draft.repository.provider.supportsTicketDraftPublication {
                    Button(publishing ? "Creating…" : "Create draft PR on \(draft.repository.provider.rawValue)") {
                        let preview = draft, proposedTitle = title, proposedBody = bodyText
                        publishing = true
                        error = nil
                        Task {
                            defer { publishing = false }
                            do {
                                let (receipt, saved) = try await model.publishTicketPR(preview, title: proposedTitle, body: proposedBody)
                                published = receipt
                                if !saved { error = "The draft was created. Marika couldn’t save its link to this ticket." }
                            } catch { self.error = error.localizedDescription }
                        }
                    }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        .disabled(publishing || checkingBranch || target != draft.branch.target
                                  || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 250 || bodyText.count > 64_000)
                }
            }
        }
        .padding(24).frame(width: 620).background(Theme.canvas)
        .interactiveDismissDisabled(publishing)
        .task(id: target) { await reviewTarget(target) }
        .onChange(of: title) { copied = false }
        .onChange(of: bodyText) { copied = false }
        .background(SpaceContentMarker(name: "ticket-pr-draft"))
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Source").font(.caption).foregroundStyle(.secondary)
                    Text(draft.branch.source + " · " + draft.branch.head.prefix(8)).font(Theme.codeSmall).textSelection(.enabled)
                }
                Spacer()
                WorkspaceChoicePicker(title: "Target branch", selection: $target,
                                      options: draft.branch.targets, label: { $0 })
                    .frame(maxWidth: 260)
            }
            TextField("Title", text: $title).textFieldStyle(.workspace)
                .background(SpaceContentMarker(name: "ticket-pr-title"))
            TextEditor(text: $bodyText)
                .font(Theme.codeSmall).frame(height: 220)
                .border(Theme.hairline).accessibilityLabel("Pull request description")
            if checkingBranch {
                ProgressView("Checking committed changes…").controlSize(.small)
            } else if target == draft.branch.target {
                DisclosureGroup("Files in this comparison (\(draft.branch.files.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(draft.branch.files.prefix(100), id: \.self) { Text($0).textSelection(.enabled) }
                            if draft.branch.files.count > 100 { Text("And \(draft.branch.files.count - 100) more") }
                        }.font(Theme.codeSmall).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 100)
                }.font(.caption)
            }
            Text(draft.repository.provider.supportsTicketDraftPublication
                 ? "Push the reviewed commit from Changes before creating the draft."
                 : "Copy the draft to create it on this host’s website.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func reviewTarget(_ requested: String) async {
        guard published == nil, !publishing else { return }
        error = nil
        guard requested != draft.branch.target else { checkingBranch = false; return }
        checkingBranch = true
        defer { if target == requested { checkingBranch = false } }
        do {
            let next = try await model.prepareTicketPR(draft.ticketID, target: requested)
            guard !Task.isCancelled, target == requested else { return }
            if title == draft.text.title { title = next.text.title }
            if bodyText == draft.text.body { bodyText = next.text.body }
            draft = next
        } catch {
            guard !Task.isCancelled, target == requested else { return }
            self.error = error.localizedDescription
        }
    }
}
