import MarikaCore
import SwiftUI

struct AgentTicketCreationSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let spaceID: UUID
    let didLaunch: (UUID) -> Void
    @State private var projectID: UUID?
    @State private var request = ""
    @State private var isStarting = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var projects: [Project] { model.workspace.projects(in: spaceID).filter { $0.runtime == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Create ticket with AI", systemImage: "sparkles")
                .font(.system(size: 19, weight: .semibold))
            WorkspaceFormField(title: "Project") {
                WorkspaceSelect(title: "Project", selection: $projectID, options: projects.map { Optional($0.id) },
                    label: { $0.flatMap(model.project(id:))?.name ?? "Choose a project" }, symbol: "folder")
            }
            WorkspaceFormField(title: "What should the ticket cover?") {
                TextEditor(text: $request)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 135)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Theme.action : Theme.hairline) }
                    .focused($focused)
                    .accessibilityLabel("Ticket request")
                    .background(SpaceContentMarker(name: "space-ticket-ai-request"))
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isStarting)
                Button(isStarting ? "Starting…" : "Create ticket", systemImage: "sparkles", action: submit)
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    .disabled(isStarting || !projects.contains(where: { $0.id == projectID }) || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .background(SpaceContentMarker(name: "space-ticket-ai-submit"))
            }
        }
        .padding(24)
        .frame(width: 470)
        .background(Theme.canvas)
        .interactiveDismissDisabled(isStarting)
        .onAppear {
            projectID = model.workspace.preferredProject(in: spaceID).flatMap { $0.runtime == nil ? $0.id : nil } ?? projects.first?.id
            focused = true
        }
    }

    private func submit() {
        guard let projectID else { return }
        let request = request
        isStarting = true
        error = nil
        Task {
            defer { isStarting = false }
            do {
                let sessionID = try await model.launchTicketCreation(in: spaceID, projectID: projectID, request: request)
                didLaunch(sessionID)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
