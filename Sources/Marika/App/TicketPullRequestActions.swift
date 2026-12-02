import Foundation
import MarikaCore

struct TicketPullRequestDraft: Identifiable {
    let id = UUID()
    let ticketID: UUID
    let work: TicketWork
    let repository: HostingRepository
    let branch: PullRequestBranch
    let text: TicketPullRequestText

    func matches(_ current: PullRequestBranch) -> Bool {
        branch.origin == current.origin && branch.source == current.source && branch.target == current.target
            && branch.head == current.head && branch.base == current.base
    }
}

extension AppModel {
    func prepareTicketPR(_ id: UUID, target: String? = nil) async throws -> TicketPullRequestDraft {
        let (ticket, work, project) = try ticketPRWork(id)
        let branch = try await RepositoryActions(root: project.url, environment: gitEnvironment).pullRequestBranch(target: target)
        let (current, latest, linked) = try ticketPRWork(id)
        guard work == latest, ticket == current, linked.url == project.url, let result = work.result else {
            throw TicketWorkError("The ticket changed. Review the latest work and try again.")
        }
        guard !branch.files.isEmpty else { throw TicketWorkError("The branch has no committed changes compared with \(branch.target).") }
        let hosting = projectRuntimeTools[project.id]?.hosting
        let provider = hosting?.remote == branch.origin ? hosting?.provider : nil
        let repository = try HostingRepository(remote: branch.origin, provider: provider)
        return TicketPullRequestDraft(ticketID: id, work: work, repository: repository, branch: branch,
                                      text: TicketPullRequestText(ticket: ticket, branch: branch, result: result))
    }

    func publishTicketPR(_ draft: TicketPullRequestDraft, title: String, body: String) async throws -> (TicketPullRequest, saved: Bool) {
        guard draft.repository.provider.supportsTicketDraftPublication else {
            throw TicketWorkError("Copy the draft and create it on this repository’s website.")
        }
        let id = draft.ticketID
        guard publishingTicketPRs.insert(id).inserted else { throw TicketWorkError("Marika is already creating a draft for this ticket.") }
        defer { publishingTicketPRs.remove(id) }
        let (_, work, project) = try ticketPRWork(id)
        guard work == draft.work else { throw TicketWorkError("Ticket work changed. Prepare a new draft.") }
        let git = RepositoryActions(root: project.url, environment: gitEnvironment)
        let hosting = GitHostingService(root: project.url, environment: gitEnvironment)
        let branch = try await git.pullRequestBranch(target: draft.branch.target)
        guard draft.matches(branch) else { throw TicketWorkError("The branch changed. Prepare a new draft to review the current commit.") }
        // Check the exact hosted revisions before sending the edited PR content.
        try await hosting.verifyBranches(branch, in: draft.repository)
        let finalBranch = try await git.pullRequestBranch(target: branch.target)
        let (_, latest, linked) = try ticketPRWork(id)
        guard draft.matches(finalBranch), latest == work, linked.url == project.url else {
            throw TicketWorkError("The ticket or branch changed. Prepare a new draft to review the latest work.")
        }
        try Task.checkCancellation()
        let item = try await hosting.create(draft.repository, kind: .pullRequest, title: title, body: body,
                                            source: branch.source, target: branch.target, draft: true)
        let receipt = TicketPullRequest(number: item.number, url: item.url)
        guard let location = ticketLocation(id),
              let index = location.ticket.work?.firstIndex(where: { $0.sessionID == work.sessionID }) else { return (receipt, false) }
        updateSpaceTicket(id, in: location.spaceID) { $0.work?[index].pullRequest = receipt }
        return (receipt, await save())
    }

    private func ticketPRWork(_ id: UUID) throws -> (SpaceTicket, TicketWork, Project) {
        guard !isShuttingDown, !Task.isCancelled else { throw CancellationError() }
        guard let location = ticketLocation(id), !location.ticket.archived,
              let work = location.ticket.work?.last, work.acceptedAt != nil, work.result?.outcome == .completed,
              !ticketHasActiveWork(location.ticket), !launchingTickets.contains(id), !acceptingTickets.contains(id) else {
            throw TicketWorkError("Accept the latest reviewed work before preparing a pull request.")
        }
        guard work.pullRequest == nil else { throw TicketWorkError("This run already has a pull request.") }
        guard location.ticket.projectID == work.projectID, let project = project(id: work.projectID),
              project.spaceID == location.spaceID, project.runtime == nil else {
            throw TicketWorkError("Prepare draft pull requests from a linked local project.")
        }
        guard try ticketContext(id).digest == work.contextDigest else {
            throw TicketWorkError("Ticket requirements changed since review. Start a new run before preparing a pull request.")
        }
        return (location.ticket, work, project)
    }
}
