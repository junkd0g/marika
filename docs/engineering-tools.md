# Devices, workflows and Git hosting

Open these tools from the project's **+** menu or search for their names in the command palette.

For creating and building native SwiftUI iPhone apps, see [iPhone development](iphone-development.md).

## Devices

**Devices** lists available iOS simulators and ADB-connected Android emulators or physical devices.
Choose one to see its screenshot preview, refreshed every two seconds while the panel is visible.
Click or drag the preview to tap or swipe; use **Home** and **Send** to type text, launch an app by
its bundle/package identifier or open a URL. **Install app** accepts a simulator `.app` or Android
APK. **Inspect** displays the accessibility hierarchy. Closing the panel stops preview polling,
not the device.

iOS needs a full Xcode installation selected as the active developer directory. Boot simulators
from the panel. Pointer input, typing and accessibility inspection also require
[idb and its companion](https://fbidb.io/). Pointer input is disabled until idb reports the screen's
coordinate dimensions. Android needs SDK Platform-Tools (`adb`) on PATH. Start an emulator in
Android Studio, or connect and authorize a physical device, then refresh the list. ADB text entry
in this version supports single-line ASCII; use the device keyboard for other text.

**Agent access** grants this project's agents access only to the selected device. Choosing another
device clears that grant. Agents can list, capture and inspect that device and invoke taps, swipes,
typing, app launch, URLs and Home through `device_*` tools. Read-only agent sessions cannot invoke
input actions. The device screen and accessibility hierarchy are shared with the chosen provider
when an agent uses these tools; they are not attached to ordinary chats automatically.

## Workflows

**Workflows → New workflow** starts an editable triage/fix/review template. Each step is an agent
task, local shell command, or explicit human approval. Set the agent, permission mode and timeout
for each agent step. Save, provide optional input, then choose **Run**.

Every run snapshots its definition and works in one isolated Git worktree shared by its steps.
Repository setup runs once when creating it. Completed outputs, step statuses, attempt counts and
agent conversations are saved locally. **Open agent** handles provider approval prompts;
**Approve and continue** advances a workflow approval. **Review changes** opens the final agent's
worktree review. Creating a run requires a Git repository with an initial commit.

A failed or interrupted step stops the run. **Retry unfinished step** keeps completed steps and
repeats the unfinished one. Review its output first: a command interrupted after making changes
may have already produced side effects. After app restart, active runs become interrupted and
wait for this explicit retry. Completed steps do not replay. Cancelling a run interrupts its agent
or command; removing a project also cancels its active workflows.

Enable a cron schedule and choose a time zone for recurring runs. Schedules require the app to be
open and the Mac awake; missed schedules produce one catch-up run, and runs of the same workflow
do not overlap. There are at most four running or queued workflows at once.

Enable **Allow authenticated local webhooks** to accept POST requests at
`http://127.0.0.1:8742/workflows`. The port can be changed in Workflows. **Copy webhook request**
copies the endpoint, a bearer token and an example body with `projectID`, `workflowID`, `eventID`
and `input`. Keep the copied token private; it is stored in Keychain, not the workspace. Requests
must use a unique event ID; repeated IDs return the existing run rather than repeating work.
Accepted requests return HTTP 202, rejected requests HTTP 409, and unauthenticated requests HTTP
401. External services need a user-configured local forwarder; Marika does not expose a public
webhook server. Payloads become reference context for agent steps and never replace command text.

## Git Hosting

**Git Hosting** detects the `origin` remote and supports GitHub, GitLab, Bitbucket Cloud and Gitea
APIs. Choose a provider for a self-hosted remote. It lists open pull/merge requests and issues in
pages of 50, displays descriptions and branch names, fetches PR diffs, and opens host links.
**Use in Chat** adds the selected item to a draft for review. **Create** opens an issue or draft PR
form; push its source branch using Changes first. Comments are posted only after confirmation.

GitHub and GitLab use the installed `gh` and `glab` CLI's existing authentication. **Account** shows
the host-specific sign-in command. Bitbucket Cloud and Gitea use a token entered in **Account** and
stored in Keychain for that host. Bitbucket accepts a current API/access token with appropriate
repository and pull-request scopes. Tokens are never placed in repository URLs or command
arguments. HTTPS redirects are allowed only within the same API origin.

Bitbucket Cloud [removed its native issue tracker in August 2026](https://developer.atlassian.com/cloud/bitbucket/changelog/),
so this integration exposes its pull requests. GitHub, GitLab and Gitea support both issues and PRs.
Merging and approving PRs remain on the hosting provider; Marika provides native review, creation
and comment workflows. Remote SSH project runtimes should use their host's terminal for Git
hosting operations; this panel uses the local repository and local CLI accounts.

Tests use local protocol fixtures and mock services. Live accounts, physical devices and idb
interaction require the user's own installed tools and credentials.
