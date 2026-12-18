import MarikaCore
import SwiftUI

struct CodeReviewResultsView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let run: CodeReviewRun
    @State private var showDismissed = false
    @State private var evidenceFinding: CodeReviewFinding?

    var body: some View {
        let findings = run.findings
        let dismissed = run.dismissedFindings ?? []
        let dismissedCount = findings.count { dismissed.contains($0.id) }
        let visible = findings.filter { showDismissed || !dismissed.contains($0.id) }
        let submitted = run.assignments.count { $0.report != nil }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(run.target).font(.title3.bold()).textSelection(.enabled)
                    Text("\(run.source.rawValue) · \(run.files) changed files").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Text("\(submitted) of \(run.assignments.count) reports received")
                        Spacer()
                        Text("\(findings.count - dismissedCount) open · \(dismissedCount) dismissed")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .workspaceCard()

                if dismissedCount > 0 {
                    Toggle("Show dismissed", isOn: $showDismissed).toggleStyle(.checkbox)
                        #if DEBUG
                            .background(DebugViewMarker(name: "code-review-show-dismissed"))
                        #endif
                }
                if visible.isEmpty {
                    emptyState(open: findings.count - dismissedCount, submitted: submitted)
                }
                ForEach(ScanFinding.Severity.allCases, id: \.self) { severity in
                    let groups = visible.filter { $0.primary.severity == severity }
                    if !groups.isEmpty {
                        findingsSection(severity, groups: groups)
                    }
                }
                reviewerReports
            }
            .padding(22)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $evidenceFinding) { finding in
            CodeReviewEvidenceView(finding: finding, run: run, project: project)
        }
        #if DEBUG
            .background(DebugViewMarker(name: "code-review-results"))
        #endif
    }

    private func emptyState(open: Int, submitted: Int) -> some View {
        let title: String
        let detail: String
        if submitted == 0 {
            title = "No reports yet"
            detail = "Findings appear here as reviewers submit them. Open a reviewer’s chat below to see its progress."
        } else if open == 0, !(run.dismissedFindings ?? []).isEmpty {
            title = "No open findings"
            detail = "Turn on Show dismissed to revisit the findings you dismissed."
        } else {
            title = "No findings reported"
            detail = submitted == run.assignments.count ? "All reviewers submitted their reports." : "Other reviewers can still submit reports."
        }
        return ContentUnavailableView(title, systemImage: "checklist", description: Text(detail))
            .frame(maxWidth: .infinity)
    }

    private func findingsSection(_ severity: ScanFinding.Severity, groups: [CodeReviewFindingGroup]) -> some View {
        let files = Dictionary(grouping: groups, by: { $0.primary.path })
        return VStack(alignment: .leading, spacing: 12) {
            Text(severity.rawValue.capitalized + " · \(groups.count)").font(.headline)
                .foregroundStyle(severity == .high ? .red : severity == .medium ? Theme.attention : .secondary)
            ForEach(files.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { path in
                Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                ForEach(files[path] ?? []) { group in findingCard(group) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func findingCard(_ group: CodeReviewFindingGroup) -> some View {
        let finding = group.primary
        let dismissed = run.dismissedFindings?.contains(group.id) == true
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(finding.title).font(.headline).textSelection(.enabled)
                Spacer(minLength: 8)
                if dismissed { Text("Dismissed").font(.caption).foregroundStyle(.secondary) }
            }
            Text(finding.impact).textSelection(.enabled)
            Text(finding.action).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button {
                    evidenceFinding = finding
                } label: {
                    Label("Line \(finding.line)" + (finding.side == .before ? " (before)" : ""), systemImage: "chevron.left.forwardslash.chevron.right")
                }
                #if DEBUG
                    .background(DebugViewMarker(name: "code-review-open-evidence"))
                #endif
                if !dismissed {
                    Button("Fix with agent…") {
                        Task { await model.draftCodeReviewFix(finding, run: run, projectID: project.id) }
                    }
                    #if DEBUG
                        .background(DebugViewMarker(name: "code-review-fix-finding"))
                    #endif
                }
                Spacer()
                Button(dismissed ? "Restore" : "Dismiss") {
                    model.setCodeReviewFindingDismissed(group.id, dismissed: !dismissed, runID: run.id, projectID: project.id)
                }
                #if DEBUG
                    .background(DebugViewMarker(name: "code-review-dismiss-finding"))
                #endif
            }
            .buttonStyle(WorkspaceButtonStyle(compact: true))
            DisclosureGroup(group.reports.count == 1 ? "1 reviewer reported this" : "\(group.reports.count) reviewers reported this") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(group.reports) { report in
                        HStack {
                            Text(reviewerLabel(report.reviewer)).font(.subheadline.weight(.medium))
                            Spacer()
                            openChatButton(report.id)
                        }
                        if report.finding.impact != finding.impact {
                            Text(report.finding.impact).font(.callout).textSelection(.enabled)
                        }
                        if report.finding.action != finding.action {
                            Text(report.finding.action).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .workspaceCard(padding: 15)
    }

    private var reviewerReports: some View {
        DisclosureGroup("Reviewer reports") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(run.assignments) { assignment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(reviewerLabel(assignment.reviewer)).font(.subheadline.weight(.medium))
                            Spacer()
                            openChatButton(assignment.id)
                        }
                        if let report = assignment.report {
                            Text(report.summary).font(.callout).textSelection(.enabled)
                        } else {
                            Text(reportStatus(assignment)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .workspaceCard()
    }

    private func reportStatus(_ assignment: CodeReviewAssignment) -> String {
        switch assignment.status {
        case .queued: "Queued"
        case .starting: "Starting"
        case .failed: assignment.error ?? "Launch failed"
        case .started: model.controllers[assignment.id]?.isBusy == true ? "Reviewing" : "No report submitted"
        }
    }

    private func reviewerLabel(_ reviewer: CodeReviewReviewer) -> String {
        let name = reviewer.model.map { model.modelName($0, for: reviewer.provider) } ?? "Default model"
        return reviewer.provider.shortName + " · " + name
    }

    @ViewBuilder private func openChatButton(_ id: UUID) -> some View {
        if model.workspace.sessions.contains(where: { $0.id == id }) {
            Button("Open chat") { model.openAgentChat(id) }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
        }
    }
}

private struct CodeReviewEvidenceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let finding: CodeReviewFinding
    let run: CodeReviewRun
    let project: Project
    @State private var excerpt: CodeReviewEvidence?
    @State private var canOpenFile = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(finding.path + ":\(finding.line)").font(.headline.monospaced()).textSelection(.enabled)
            Text("Saved diff · \(finding.side == .before ? "Before" : "After")")
                .font(.caption).foregroundStyle(.secondary)
            if loading { ProgressView().controlSize(.small) }
            if let excerpt {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(excerpt.lines.indices, id: \.self) { index in
                            diffLine(excerpt.lines[index], highlighted: index == excerpt.highlightedIndex)
                        }
                    }
                    .padding(8)
                }
                .frame(minHeight: 110, idealHeight: 240, maxHeight: 280)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8))
                .textSelection(.enabled)
            }
            if let error { Text(error).font(.callout).foregroundStyle(Theme.attention) }
            HStack {
                Spacer()
                if canOpenFile {
                    Button("Open in editor") { Task { await openFile() } }.buttonStyle(WorkspaceButtonStyle())
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
            }
        }
        .padding(22)
        .frame(minWidth: 640)
        .task { await load() }
        #if DEBUG
            .background(DebugViewMarker(name: "code-review-evidence"))
        #endif
    }

    private func diffLine(_ line: DiffLine, highlighted: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(line.oldNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing).foregroundStyle(.secondary)
            Text(line.newNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing).foregroundStyle(.secondary)
            Text(line.kind == .addition ? "+" : line.kind == .deletion ? "−" : " ")
                .foregroundStyle(line.kind == .addition ? Theme.addition : Theme.deletion)
            Text(line.text).fixedSize(horizontal: true, vertical: false)
        }
        .font(Theme.code)
        .frame(minWidth: 565, minHeight: 17, alignment: .leading)
        .background(highlighted ? Theme.action.opacity(0.2) : .clear)
    }

    private func load() async {
        defer { loading = false }
        do {
            excerpt = try await model.store.codeReviewEvidence(finding, id: run.id, projectID: project.id)
            if excerpt == nil { error = "This line is unavailable in the saved diff." }
        } catch {
            self.error = error.localizedDescription
        }
        canOpenFile = await model.codeReviewLiveFile(finding, run: run, project: project) != nil
    }

    private func openFile() async {
        guard let root = await model.codeReviewLiveFile(finding, run: run, project: project),
              model.selectedProject?.id == project.id else {
            canOpenFile = false
            error = "The checked-out file changed. The saved diff shows the original line."
            return
        }
        dismiss()
        model.openLocation(path: finding.path, line: finding.line, root: root)
    }
}
