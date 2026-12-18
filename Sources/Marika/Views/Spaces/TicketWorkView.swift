import MarikaCore
import SwiftUI

struct TicketWorkBadge: View {
    @Environment(AppModel.self) private var model
    let ticket: SpaceTicket
    var body: some View {
        if let work = model.displayedTicketWork(ticket) {
            let status = model.ticketWorkStatus(work)
            Label(status.title, systemImage: status.symbol).font(.system(size: 10, weight: .medium))
                .foregroundStyle(status.color).lineLimit(1)
                .accessibilityLabel("Agent work: " + status.title)
        }
    }
}

struct TicketWorkView: View {
    @Environment(AppModel.self) private var model
    let ticketID: UUID
    var navigate: (@escaping () -> Void) -> Void
    @State private var error: String?
    @State private var showsIncident = true
    @State private var preparingPR = false
    @State private var prDraft: TicketPullRequestDraft?
    private var ticket: SpaceTicket? { model.ticketLocation(ticketID)?.ticket }
    private var work: TicketWork? { ticket.flatMap(model.displayedTicketWork) }
    private var deliveryRun: WorkflowRun? {
        guard let projectID = ticket?.projectID else { return nil }
        return model.project(id: projectID)?.workflowRuns?.last { $0.ticketID == ticketID && $0.delivery != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
        if let ticket, !ticket.archived, let projectID = ticket.projectID, let project = model.project(id: projectID), project.runtime == nil {
            let runs = project.workflowRuns?.filter { $0.ticketID == ticket.id } ?? []
            if let run = runs.last, run.delivery == nil {
                Button("Team run · " + run.status.rawValue.capitalized, systemImage: "person.3") {
                    navigate {
                        model.workflowTicketSelection = ticket.id
                        model.openProject(project, tab: .workflows)
                    }
                }.buttonStyle(WorkspaceButtonStyle(compact: true))
            }
            if let run = runs.last, run.teamReview != nil, work?.workflowRunID != run.id, ticket.status != .done {
                Button(run.delivery == nil ? "Review team result" : "Review delivery result", systemImage: "checklist") {
                    Task {
                        do { try await model.reviewTeamResult(ticketID, runID: run.id); error = nil }
                        catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(WorkspaceButtonStyle(compact: true))
            }
        }
        if let source = ticket?.qaSource {
            Button("Open QA evidence and retest", systemImage: "checklist") { navigate { model.openQA(source) } }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
        }
        if let source = ticket?.designSource {
            Button("Open linked Design", systemImage: "square.stack.3d.up") {
                navigate {
                    model.openDesign(for: source.projectID)
                    model.designCanvases[source.projectID]?.selection = Set(source.elementIDs)
                    model.designCanvases[source.projectID]?.fitSelection()
                }
            }.buttonStyle(WorkspaceButtonStyle(compact: true))
            if let project = model.project(id: source.projectID),
               let test = project.qa?.cases.first(where: { $0.ticketID == ticketID && !$0.archived }) {
                Button("Review visual QA", systemImage: "camera.viewfinder") {
                    navigate {
                        model.openProject(project, tab: .qa)
                        let qa = model.qa(for: project)
                        qa.section = "Cases"; qa.selectedCaseID = test.id
                        if let address = test.steps.first?.automation?.value {
                            model.browser(for: project).navigate(address)
                            qa.openBrowser()
                        }
                    }
                }.buttonStyle(WorkspaceButtonStyle(compact: true))
            }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let run = deliveryRun, let delivery = run.delivery, let projectID = ticket?.projectID {
                    let timeline = FactoryTimeline(projectID: projectID, run: run, progress: delivery,
                        accepted: ticket?.work?.contains { $0.workflowRunID == run.id && $0.acceptedAt != nil } == true,
                        navigate: navigate)
                    if let work, work.startedAt > run.createdAt && work.workflowRunID != run.id {
                        DisclosureGroup("Previous Software Factory run") { timeline }
                    } else { timeline }
                }
                if let incident = ticket?.containerIncident {
                    DisclosureGroup("Incident evidence", isExpanded: $showsIncident) {
                        ContainerIncidentEvidenceView(incident: incident)
                    }
                }
                if let ticket, let work, deliveryRun?.active != true {
                    let controller = model.controllers[work.sessionID]
                    let status = model.ticketWorkStatus(work)
                    HStack {
                        Label(status.title, systemImage: status.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(status.color)
                        Spacer()
                        Text(work.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    if let controller, controller.isBusy {
                        if controller.pendingApproval == nil { Text(controller.progressLabel).foregroundStyle(.secondary) }
                        WorkTiming(start: controller.turnStartedAt, last: controller.lastProgressAt)
                    }
                    if let request = controller?.pendingApproval {
                        Label(request.title, systemImage: "lock").font(.title3.weight(.medium)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).workspaceCard()
                    } else if let detail = status.detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled) }
                    HStack(spacing: 8) {
                        if model.workspace.sessions.contains(where: { $0.id == work.sessionID }) {
                            Button(controller?.pendingApproval != nil ? "Review approval" : "Open agent", systemImage: "bubble.left") {
                                navigate { model.openAgentChat(work.sessionID) }
                            }.buttonStyle(WorkspaceButtonStyle(kind: controller?.pendingApproval == nil ? .secondary : .primary))
                                .background(SpaceContentMarker(name: "ticket-work-open-agent"))
                        }
                        if controller?.isBusy == true {
                            Spacer()
                            Button("Stop", systemImage: "stop.fill", role: .destructive) { controller?.interrupt() }
                                .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                        }
                    }
                    if let result = work.result {
                        Divider()
                        if let reply = result.reply {
                            Text(reply).font(.system(size: 12)).lineLimit(6).textSelection(.enabled)
                            if reply.count > 300 || reply.components(separatedBy: "\n").count > 6 {
                                DisclosureGroup("Read full result") { Text(reply).font(.system(size: 12)).textSelection(.enabled) }.font(.caption)
                            }
                        }
                        if !result.changedFiles.isEmpty {
                            Text("Changed files").font(.system(size: 11, weight: .semibold))
                            ForEach(result.changedFiles.prefix(10), id: \.self) { Text($0).font(Theme.codeSmall).textSelection(.enabled) }
                            if result.changedFiles.count > 10 { Text("And \(result.changedFiles.count - 10) more").font(.caption).foregroundStyle(.secondary) }
                        }
                        if model.project(id: work.projectID) != nil, model.workspace.sessions.contains(where: { $0.id == work.sessionID }) {
                            Button("Review changes", systemImage: "doc.text.magnifyingglass") {
                                navigate {
                                    if work.workflowRunID != nil || controller?.meta.agentTask?.workspace != nil { Task { await model.openAgentReview(work.sessionID) } }
                                    else if let project = model.project(id: work.projectID) { model.openProject(project); model.switchPanel(.changes) }
                                }
                            }.buttonStyle(WorkspaceButtonStyle(kind: .secondary, compact: true))
                                .background(SpaceContentMarker(name: "ticket-work-changes"))
                        }
                        checks(work, controller: controller)
                        if let project = model.project(id: work.projectID),
                           project.artifacts?.contains(where: { $0.kind == .browser && $0.sessionID == work.sessionID }) == true {
                            Button("Open browser evidence", systemImage: "camera.viewfinder") {
                                navigate { model.showExperience("Artifacts", project: project) }
                            }.buttonStyle(.link)
                        }
                    }
                    let previous = (ticket.work ?? []).filter { $0.sessionID != work.sessionID }.reversed()
                    if !previous.isEmpty {
                        Divider()
                        DisclosureGroup("Other runs (\(previous.count))") {
                            ForEach(Array(previous)) { run in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(run.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                                    Text(model.ticketWorkStatus(run).title).font(.system(size: 12, weight: .medium))
                                    if let reply = run.result?.reply { Text(reply).font(.caption).textSelection(.enabled) }
                                    if let record = run.result?.verification { savedChecks(record) }
                                    if model.workspace.sessions.contains(where: { $0.id == run.sessionID }) {
                                        Button("Open agent") { navigate { model.openAgentChat(run.sessionID) } }.buttonStyle(.link)
                                    }
                                }.padding(.vertical, 8)
                            }
                        }.font(.system(size: 12))
                    }
                } else if let ticket, deliveryRun == nil {
                    ContentUnavailableView("Work starts here", systemImage: "person.badge.plus", description:
                        Text(ticket.projectID == nil ? "Choose a project in Properties, link any useful notes, then start work." : "Start an agent with the ticket description and linked notes. Its progress, changes and checks will stay here."))
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        if let error { Text(error).font(.caption).foregroundStyle(Theme.attention).textSelection(.enabled) }
        if let ticket, let work, deliveryRun?.active != true { acceptance(ticket, work: work) }
        }
        .task(id: work?.sessionID) { if let work, model.workspace.sessions.contains(where: { $0.id == work.sessionID }) { await model.open(work.sessionID) } }
        .sheet(item: $prDraft) { draft in TicketPullRequestView(draft: draft).environment(model) }
        .background(SpaceContentMarker(name: "ticket-work-view"))
    }

    @ViewBuilder private func acceptance(_ ticket: SpaceTicket, work: TicketWork) -> some View {
        if work.acceptedAt != nil {
            Divider()
            Label("Result accepted" + (ticket.status == .done ? " · Ticket Done" : ""), systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                .background(SpaceContentMarker(name: "ticket-work-accepted"))
            if let request = work.pullRequest {
                if let url = request.url { Link("Open draft PR #\(request.number)", destination: url) }
                else { Text("Draft PR #\(request.number) created").font(.caption).foregroundStyle(.secondary) }
            } else if !ticket.archived, work.sessionID == ticket.work?.last?.sessionID,
                      let project = model.project(id: work.projectID), project.runtime == nil {
                Button(preparingPR ? "Preparing…" : "Prepare PR…", systemImage: "arrow.triangle.branch") {
                    preparingPR = true
                    Task {
                        defer { preparingPR = false }
                        do { prDraft = try await model.prepareTicketPR(ticketID); error = nil }
                        catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(WorkspaceButtonStyle(kind: .secondary, compact: true))
                    .disabled(preparingPR)
                    .background(SpaceContentMarker(name: "ticket-prepare-pr"))
            }
        } else if work.sessionID == ticket.work?.last?.sessionID, work.result != nil {
            Divider()
            let issue = model.ticketAcceptanceIssue(ticket)
            if let issue { Text(issue.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            else if model.controllers[work.sessionID]?.meta.agentTask?.workspace?.status == .ready {
                HStack {
                    Text("Review isolated changes before accepting this result.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Review changes", systemImage: "arrow.right") {
                        navigate { Task { await model.openAgentReview(work.sessionID) } }
                    }.buttonStyle(WorkspaceButtonStyle(kind: .primary))
                }.padding(12).background(Theme.selection, in: RoundedRectangle(cornerRadius: 12))
            }
            Button(model.acceptingTickets.contains(ticketID) ? "Accepting…" : "Accept result", systemImage: "checkmark") {
                Task { do { try await model.acceptTicketResult(ticketID); error = nil } catch { self.error = error.localizedDescription } }
            }.buttonStyle(WorkspaceButtonStyle(kind: model.controllers[work.sessionID]?.meta.agentTask?.workspace?.status == .ready ? .secondary : .primary))
                .disabled(issue != nil || model.acceptingTickets.contains(ticketID))
                .background(SpaceContentMarker(name: "ticket-work-accept"))
        }
    }

    @ViewBuilder private func checks(_ work: TicketWork, controller: SessionController?) -> some View {
        Divider()
        Text("Checks").font(.system(size: 11, weight: .semibold))
        if let runID = work.workflowRunID, let run = model.workflowRun(runID, projectID: work.projectID) {
            if run.sourceChecks.isEmpty { Text("Add a source check to the workflow and run it again before accepting.").font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(run.sourceChecks.enumerated()), id: \.offset) { _, record in savedChecks(record) }
        } else if let controller {
            if controller.meta.taskVerification != nil { TaskVerificationFeedback(session: controller).font(.caption) }
            else { Text("Checks have not been run.").font(.caption).foregroundStyle(.secondary) }
            if let record = controller.meta.taskVerification {
                DisclosureGroup(record.succeeded == false ? "Checks failed · Review output" : "Test output") {
                    Text(record.output).font(Theme.codeSmall).textSelection(.enabled)
                }.font(.caption)
                if record.succeeded == false, !controller.isBusy, model.taskVerifications[work.sessionID]?.running != true {
                    Button("Discuss fixes with the agent") { navigate { model.openAgentChat(work.sessionID) } }.buttonStyle(.link)
                }
            }
            if model.taskVerifications[work.sessionID]?.running == true {
                HStack { ProgressView().controlSize(.mini); Text("Running checks…").font(.caption)
                    Button("Stop checks") { model.taskVerifications[work.sessionID]?.stop() }.buttonStyle(.link) }
            } else {
                Button(controller.meta.taskVerification == nil ? "Run checks" : "Run checks again", systemImage: "play.fill") { model.taskVerification(for: work.sessionID).run() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .secondary, compact: true))
                    .disabled(controller.isBusy || model.project(id: work.projectID)?.runtime != nil || model.taskVerifications[work.sessionID]?.hasUnsavedInputs == true)
                    .background(SpaceContentMarker(name: "ticket-work-run-checks"))
            }
        } else if let record = work.result?.verification { savedChecks(record) }
        else { Text("No saved checks.").font(.caption).foregroundStyle(.secondary) }
    }

    private func savedChecks(_ record: TaskVerificationRecord) -> some View {
        DisclosureGroup("Last checks: " + (record.succeeded == true ? "Passed" : record.succeeded == false ? "Failed" : "Incomplete")) {
            Text(record.command).font(.caption).foregroundStyle(.secondary)
            Text(record.output).font(Theme.codeSmall).textSelection(.enabled)
        }.font(.caption)
    }
}

struct TicketNotesPicker: View {
    @Environment(AppModel.self) private var model
    let ticketID: UUID
    let spaceID: UUID
    var navigate: (@escaping () -> Void) -> Void
    private var notes: [SpaceNote] { model.workspace.spaces.first { $0.id == spaceID }?.notes ?? [] }
    private var selected: Set<UUID> { Set(model.ticket(ticketID, in: spaceID)?.linkedNoteIDs ?? []) }
    var body: some View {
        WorkspaceFormField(title: "Linked notes") {
            Menu {
                ForEach(notes) { note in
                    Button { toggle(note.id) } label: {
                        if selected.contains(note.id) { Label(note.displayTitle, systemImage: "checkmark") }
                        else { Text(note.displayTitle + (note.archived ? " (Archived)" : "")) }
                    }
                }
                if notes.isEmpty { Text("No notes in this space") }
            } label: { Label(selected.isEmpty ? "Link notes" : "\(selected.count) linked", systemImage: "doc.text") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).workspaceControl(height: 36)
                .accessibilityLabel("Link notes to ticket")
                .background(SpaceContentMarker(name: "ticket-linked-notes"))
            ForEach(notes.filter { selected.contains($0.id) }) { note in
                HStack(spacing: 6) {
                    Button(note.displayTitle) { navigate { model.openNote(note.id, in: spaceID) } }
                        .buttonStyle(.link).lineLimit(2).multilineTextAlignment(.leading)
                        .background(SpaceContentMarker(name: "ticket-note-link-" + note.id.uuidString))
                    Spacer(minLength: 0)
                    Button { toggle(note.id) } label: { Image(systemName: "xmark").frame(width: 18, height: 22).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Unlink " + note.displayTitle)
                }.font(.system(size: 11))
            }
        }
    }
    private func toggle(_ id: UUID) {
        model.updateSpaceTicket(ticketID, in: spaceID) { ticket in
            var ids = Set(ticket.linkedNoteIDs ?? [])
            if !ids.insert(id).inserted { ids.remove(id) }
            ticket.linkedNoteIDs = Array(ids)
        }
    }
}

struct TicketWorkStatus {
    let title: String
    let symbol: String
    let color: Color
    var detail: String?
}

extension AppModel {
    func displayedTicketWork(_ ticket: SpaceTicket) -> TicketWork? {
        ticket.work?.last(where: { controllers[$0.sessionID]?.isBusy == true }) ?? ticket.work?.last
    }
    func ticketWorkStatus(_ work: TicketWork) -> TicketWorkStatus {
        let controller = controllers[work.sessionID]
        let meta = controller?.meta ?? workspace.sessions.first { $0.id == work.sessionID }
        if controller?.pendingApproval != nil { return TicketWorkStatus(title: "Needs approval", symbol: "hand.raised.fill", color: Theme.attention, detail: controller?.pendingApproval?.title) }
        if controller?.phase == .waitingForUser { return TicketWorkStatus(title: "Needs input", symbol: "questionmark.bubble", color: Theme.attention, detail: "Open the agent's chat to respond.") }
        if controller?.isBusy == true { return TicketWorkStatus(title: "Working", symbol: "circle.dotted", color: Theme.action, detail: controller?.activity ?? "The agent is working on this ticket.") }
        if work.acceptedAt != nil { return TicketWorkStatus(title: "Accepted", symbol: "checkmark.circle.fill", color: .green) }
        if meta?.agentTask?.workspace?.status == .discarded { return TicketWorkStatus(title: "Blocked", symbol: "exclamationmark.circle", color: Theme.attention, detail: "The agent's workspace was discarded.") }
        if let controller {
            let state = AgentTaskPresentation(meta: controller.meta, items: controller.items, phase: controller.phase)
            switch state.state {
            case .completed:
                if let record = controller.meta.taskVerification, let summary = TaskCompletionSummary(items: controller.items), summary.includes(record), record.succeeded != true {
                    return TicketWorkStatus(title: "Blocked", symbol: "exclamationmark.circle", color: Theme.attention, detail: record.succeeded == false ? "Checks failed. Review the output before accepting this result." : "Checks are incomplete. Run them again before accepting this result.")
                }
                return TicketWorkStatus(title: "Ready to review", symbol: "checkmark.circle", color: Theme.action)
            case .failed, .stopped: return TicketWorkStatus(title: "Blocked", symbol: "exclamationmark.circle", color: Theme.attention, detail: state.preview)
            default: return TicketWorkStatus(title: "Paused", symbol: "pause.circle", color: .secondary, detail: "Open the agent's chat to continue this work.")
            }
        }
        if let result = work.result {
            if let record = result.verification, record.date >= result.finishedAt, record.succeeded != true {
                return TicketWorkStatus(title: "Blocked", symbol: "exclamationmark.circle", color: Theme.attention, detail: "The last checks did not pass. Review the saved output.")
            }
            return TicketWorkStatus(title: result.outcome == .completed ? "Ready to review" : "Blocked", symbol: result.outcome == .completed ? "checkmark.circle" : "exclamationmark.circle", color: result.outcome == .completed ? Theme.action : Theme.attention,
                                    detail: meta == nil ? "The agent chat was removed. Its saved result is preserved below." : nil)
        }
        return TicketWorkStatus(title: "Paused", symbol: "pause.circle", color: .secondary, detail: "Open the agent's chat to resume, or start a new run.")
    }
}
