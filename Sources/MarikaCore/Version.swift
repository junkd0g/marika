public let marikaCoreVersion = "0.4.3"

public let marikaReleaseNotes = """
# What's new

- Click **Agent** beside Browser’s address bar to ask about the selected page or give the agent a task.
- The agent opens its own tab for site interactions. Use **Show agent tab** to follow along or **Take over** to pause its control.

## In 0.4.2

- Select a job, request, or workload and click **Agent** to start a task with the project's configured model.
- In **Pipelines**, diagnose a failure, make a fix in an isolated Git worktree, and rerun the job there.
- In **API Client**, run the selected request or compare two environments. Writes and comparisons require approval.
- In **Containers**, inspect workload status, events, and logs. Approve a proposed restart in the same pane.

## In 0.4.1

- Right-click another project tab and choose **Open in Split View** to work side by side, for example with Code and Terminal. Drag the divider to resize the panes.
- In **Browser**, use the same command to compare two pages. Each page has its own address bar and history.
- Switch to another tab and click either half of the pair to return. **Exit Split** leaves both tabs open.

## In 0.4.0

- Marika has a new macOS app icon.
- In **Terminal**, hold **Control** and press **Tab** to browse recent shells. Each row shows the shell name, starting folder, and process status. Release **Control** to switch or press **Esc** to cancel.

## In 0.3.9

- **Remote Spaces** connect two Macs to a shared Marika window. Open the Space menu on the host and choose **Share this Space**. On the other Mac, choose **Connect Remote Space**. Projects, edits, and agent runs stay on the host.
- **Context** shows the recipient and attachments for the next message. Use **+** for files, images, and pinned files, and review which history to carry over when switching providers.
- **Agent progress** shows the current action and an expandable checklist. Reported steps stay with the finished turn.
- In full screen, **Exit Full Screen** and **Close Window** are available in the Spaces and project menus.

## In 0.3.8

- **New Space** is visible at the top of the sidebar. Type a name and press Return. Use **⌥⌘N** when the sidebar is hidden.
- In full screen, the Spaces buttons stay clear of the macOS menu bar.
- A new Space opens with shortcuts to a project folder, notes and tickets.

## In 0.3.7

- Switch Spaces in one click at the top of the sidebar. The active Space has a checkmark.
- Start a draft from **Home**, or open a project’s **Overview** to see its tickets and Software Factory team.
- Assign models to scope, implement, review and test a ticket. Inspect each attempt in **Work** before accepting changes.
- Save code review drafts and choose how to create your first QA case.

## Earlier previews

- AI usage lists your signed-in providers in the sidebar. Open **Usage → Account limits** to see remaining quota, reset times, and when Marika checked.
- Your messages sit on the right with a small **You** label and a thin accent line. Agent replies stay on the left.
- Signed previews download updates in the background and install them when you quit Marika.
- Choose **Marika → Check for Updates…** to check and install from inside the app.
- Pinned Context keeps file references available in each Space. Right-click a text file in Code and choose **Pin to Space**.

## In 0.3.0

- Follow agent replies as they stream, open tool activity in the reply card, and jump back to new replies from chat history.
- Open a separate window from a Space or with Command-N. Reopened windows remember their display, size, and selected view.
- Use compact Agent settings for model, reasoning, and speed, and find tools under Build, Preview, or Review.
- Track usage over time, manage projects and pull requests across Git hosts, and follow resumable workflow runs.
- Build native iPhone apps, use connected devices and simulators, and review agent work in QA.
- Marika Pocket opens to Activity with live chats and approvals, shows connection status, and keeps local drafts.
- Compare installed and available versions in Marika Updates and copy your build information.
"""
