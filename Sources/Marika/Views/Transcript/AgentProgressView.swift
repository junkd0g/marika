import MarikaCore
import SwiftUI

struct AgentProgressView: View {
    @Environment(AppModel.self) private var model
    let session: SessionController

    var body: some View {
        let steps = session.livePlan
        let action = session.progressLabel
        let step = session.currentPlanStep
        let detail = step?.activeText ?? step?.text
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if session.phase == .waitingForUser {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                } else if action == "Stopping" {
                    Image(systemName: "stop.circle").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                }
                Text("\(session.meta.agent.shortName) · \(action)")
                    .font(.system(size: 12, weight: .medium)).lineLimit(1).help(action)
                Spacer(minLength: 2)
                if let url = session.activeRunURL { Link("View run", destination: url).font(.caption) }
                ViewThatFits(in: .horizontal) {
                    WorkTiming(start: session.turnStartedAt, last: session.lastProgressAt).fixedSize()
                    WorkTiming(start: session.turnStartedAt, last: nil).fixedSize()
                }
                notificationControl
            }
            if !steps.isEmpty {
                Divider()
                AgentStepsDisclosure(steps: steps, activeDetail: detail == action ? nil : detail)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .floatingPanel(cornerRadius: 12)
        .help("Work continues while you switch views.")
        #if DEBUG
        .background(DebugViewMarker(name: "agent-turn-progress"))
        #endif
    }

    private var notificationControl: some View {
        let enabled = model.workspace.preferences.taskNotifications ?? true
        return Menu {
            Toggle("Task notification banners", isOn: Binding(
                get: { model.workspace.preferences.taskNotifications ?? true },
                set: { value in model.setPreferences { $0.taskNotifications = value } }
            ))
            Text("Applies to all tasks while Marika is in the background.")
        } label: {
            Image(systemName: enabled ? "bell" : "bell.slash")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Task notifications")
        .help("Task notifications are " + (enabled ? "on" : "off"))
    }
}

struct AgentStepsDisclosure: View {
    let steps: [TodoItem]
    var activeDetail: String?
    @State private var expanded = false

    var body: some View {
        let complete = steps.count { $0.status == .completed }
        VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checklist").foregroundStyle(Theme.action)
                    Text(activeDetail ?? "Steps").lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(complete) of \(steps.count) complete").monospacedDigit()
                        .foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Hide steps" : "Show steps")
            .accessibilityValue("\(complete) of \(steps.count) complete")
            #if DEBUG
            .background(DebugViewMarker(name: "agent-steps-toggle"))
            #endif
            if expanded {
                ViewThatFits(in: .vertical) {
                    checklist.fixedSize(horizontal: false, vertical: true)
                    ScrollView { checklist }.defaultScrollAnchor(.top)
                }
                .frame(maxHeight: 150)
                #if DEBUG
                .background(DebugViewMarker(name: "agent-steps-list"))
                #endif
            }
        }
        .font(.caption)
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon(step.status))
                        .frame(width: 14)
                        .foregroundStyle(step.status == .pending ? Color.secondary : Theme.action)
                        .accessibilityHidden(true)
                    Text(step.text)
                        .foregroundStyle(step.status == .inProgress ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(statusLabel(step.status))
            }
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func icon(_ status: TodoItem.Status) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "circle.dotted.circle"
        case .pending: "circle"
        }
    }

    private func statusLabel(_ status: TodoItem.Status) -> String {
        switch status {
        case .completed: "Complete"
        case .inProgress: "In progress"
        case .pending: "Pending"
        }
    }
}
