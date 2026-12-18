import MarikaCore
import SwiftUI

struct FactoryTimeline: View {
    @Environment(AppModel.self) private var model
    let projectID: UUID
    let run: WorkflowRun
    let progress: TicketDeliveryProgress
    let accepted: Bool
    let navigate: (@escaping () -> Void) -> Void
    @State private var error: String?
    @State private var resuming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Software Factory", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                Spacer()
                Text(run.status.rawValue.capitalized).foregroundStyle(.secondary)
                if run.active {
                    Button("Stop", role: .destructive) { model.cancelWorkflow(run.id, projectID: projectID) }
                        .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                }
            }
            HStack {
                Text("Attempt \(progress.round) of \(progress.defaults.maximumRounds)").fontWeight(.medium)
                Spacer()
                Text("\(progress.defaults.reviewers.count) reviewers · \(progress.defaults.testers.count) QA agents").foregroundStyle(.secondary)
            }.padding(10).background(Theme.selection, in: RoundedRectangle(cornerRadius: 9))
            if run.status == .running || run.status == .ready {
                let latest = run.steps.filter { $0.status == .running }.compactMap { step in
                    step.sessionID.flatMap { model.controllers[$0]?.lastProgressAt }
                }.max()
                WorkTiming(start: run.createdAt, last: max(run.updatedAt, latest ?? run.updatedAt))
                Text("You can close this ticket. Keep Marika running.").font(.caption).foregroundStyle(.secondary)
            }
            if let message = error ?? run.error { Text(message).foregroundStyle(Theme.attention).textSelection(.enabled) }
            if (run.status == .failed && run.currentIndex != nil) || run.status == .interrupted || run.status == .approval {
                Button(run.status == .approval ? "Approve and continue" : "Retry step") {
                    resuming = true
                    Task {
                        defer { resuming = false }
                        do { try await model.resumeWorkflow(run.id, projectID: projectID, approve: run.status == .approval) }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(resuming)
            }
            if !progress.blockers.isEmpty {
                DisclosureGroup(run.status == .failed ? "Remaining findings" : "Feedback from the previous attempt") {
                    Text(progress.blockers.joined(separator: "\n")).font(.callout).textSelection(.enabled)
                }
            }
            ForEach(run.steps.filter { $0.step.deliveryStage?.phase == .scope }, id: \.step.id) { stage($0) }
            steps(progress.round)
            if progress.round > 1 {
                DisclosureGroup("Earlier attempts") {
                    ForEach(1..<progress.round, id: \.self) { round in
                        Text("Attempt \(round)").font(.headline)
                        steps(round)
                    }
                }
            }
            if run.active && !run.steps.contains(where: { $0.step.deliveryStage?.round == progress.round && $0.step.deliveryStage?.phase == .qa }) {
                Label("Next · Project checks and QA after review passes", systemImage: "circle").foregroundStyle(.secondary)
            }
            Label(accepted ? "Result accepted" : "Final approval", systemImage: accepted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(accepted ? Theme.addition : .secondary)
            if let board = run.board, !board.isEmpty {
                DisclosureGroup("Team updates (\(board.count))") {
                    ForEach(board) { message in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(message.author).fontWeight(.medium)
                            Text(message.text).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    }
                }
            }
        }.background(SpaceContentMarker(name: "ticket-factory-timeline"))
    }

    private func steps(_ round: Int) -> some View {
        ForEach(run.steps.filter { $0.step.deliveryStage?.round == round }, id: \.step.id) { stage($0) }
    }

    private func stage(_ item: WorkflowStepRun) -> some View {
        let good = item.status == .succeeded && item.statusLabel == "Succeeded"
        let warning = item.status == .failed || item.status == .interrupted || (item.status == .succeeded && !good)
        let symbol = good ? "checkmark.circle.fill" : warning ? "exclamationmark.circle.fill" : item.status == .running ? "clock" : "circle"
        let controller = item.sessionID.flatMap { model.controllers[$0] }
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                if let id = item.sessionID {
                    Button("Open conversation") { navigate { model.openAgentChat(id) } }.buttonStyle(.link)
                }
                if let check = item.verification {
                    Text(check.output).font(Theme.codeSmall).textSelection(.enabled)
                } else if item.step.deliveryStage?.phase == .scope, let scope = run.scopedTicket {
                    MarkdownView(text: scope)
                } else if !item.output.isEmpty {
                    Text(item.output).textSelection(.enabled)
                } else { Text(item.step.instruction).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(good ? Theme.addition : warning ? Theme.attention : Theme.ink)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.step.name).fontWeight(.medium)
                    if item.step.kind == .agent {
                        Text(item.step.model ?? item.step.agent.shortName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if item.status == .running, let controller, controller.pendingApproval != nil {
                    Button("Review request") { navigate { model.openAgentChat(controller.id) } }.buttonStyle(.link)
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(item.status == .running ? controller?.progressLabel ?? "Running" : item.statusLabel)
                            .foregroundStyle(warning ? Theme.attention : .secondary).lineLimit(1)
                        if let start = item.startedAt, let end = item.finishedAt {
                            Text(Format.duration(seconds: max(0, end.timeIntervalSince(start)))).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.font(.system(size: 12))
    }
}
