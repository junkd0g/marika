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

Choose **New goal** to give an agent an objective and one or more shell checks. Each check
records its command, output, exit status and attempt. A failed check can send the agent through
another attempt up to the configured limit. A timed-out check stops for review. Review the
worktree and observed evidence from **Run history**. After restart, retry an interrupted step
from its saved state.

**New agent team** starts with independent worker worktrees, a combine step, a separate reviewer
and an approval. Edit a step's dependencies to start it independently or wait for another
step's success or failure. Only steps with their own worktrees run in parallel. **Combine changes**
assembles disjoint worker patches in the team's worktree and reports overlapping files for
separate review. Teammates can post progress on the run's **Team board**. Select a ticket to
include its linked context and retain the link in run history.

**Workflows → New workflow** starts an editable triage/fix/review template. Each step is an agent
task, local shell command, or explicit human approval. Set the agent, permission mode and timeout
for each agent step. Save, provide optional input, then choose **Run**.

Every run snapshots its definition. Steps share an isolated Git worktree unless configured
with their own worker worktree. Repository setup runs in each newly created worktree.
Completed outputs, step statuses, attempt counts and
agent conversations are saved locally. **Open agent** handles provider approval prompts;
**Approve and continue** advances a workflow approval. **Review changes** opens the final agent's
worktree review. Creating a run requires a Git repository with an initial commit.

A failed step can activate an explicit failure branch. **Retry unfinished step** keeps completed steps
and repeats failed or interrupted work. Review its output first, since an interrupted command
may have already produced side effects. After app restart, active runs become interrupted and
wait for this explicit retry. Completed steps do not replay. Cancelling a run interrupts its agent
or command; removing a project also cancels its active workflows.

Enable a cron schedule and choose a time zone for recurring runs. Schedules require Marika or the
workflow runner to be open on an awake Mac. Missed schedules produce one catch-up run, and runs of the same workflow
do not overlap. There are at most four running or queued workflows at once.

Enable **Allow authenticated local webhooks** to accept POST requests at
`http://127.0.0.1:8742/workflows`. The port can be changed in Workflows. **Copy webhook request**
copies the endpoint, a bearer token and an example body with `projectID`, `workflowID`, `eventID`
and `input`. Keep the copied token private; it is stored in Keychain, not the workspace. Requests
must use a unique event ID; repeated IDs return the existing run rather than repeating work.
Accepted requests return HTTP 202, rejected requests HTTP 409, and unauthenticated requests HTTP
401. External services need a user-configured local forwarder; Marika does not expose a public
webhook server. Payloads become reference context for agent steps and never replace command text.

### Run a workflow host

Use **Export runner profile…** from Workflows. On the Mac that will run the jobs, install
Marika and any configured agent CLI, sign in locally, and set `projectPath` in the exported
profile to the local checkout. The profile contains the configured steps and optional setup
command, so review them before starting it.

```sh
/Applications/Marika.app/Contents/MacOS/Marika --workflow-runner \
  /absolute/path/marika-workflow-runner.json \
  /absolute/path/marika-runner-state
```

Use a dedicated state directory outside the repository and desktop workspace. The runner
locks it against a second runner and stores run results and agent sessions there. Add
`--run-now WORKFLOW_UUID` for a one-shot run. It exits successfully when that run completes.
Scheduled jobs and the loopback webhook remain available in the long-running host process.
The runner pauses at steps that need interactive approval. Pair Pocket to the runner
to inspect evidence, approve, retry, or stop its runs. See [Pocket runner setup](pocket.md#pair-with-a-workflow-runner).

### Ship a ticket

Choose **Workflow packs → Ship a Ticket**, set the **Verify the combined source** command,
then choose the ticket and run the pack. For an existing workflow, mark a command in the
shared worktree **Record a source check**. Verification compares the source inputs before
and after the command. Use a check that leaves source files intact.

After the run completes, open the ticket’s **Work** tab and choose **Review team result**.
Review and apply the combined changes, then accept the result. Marika checks that the
checkout still contains the tested files before allowing acceptance. Commit the reviewed changes
on a branch to prepare a PR. The draft includes the checked commit, recorded commands, and
available QA and browser evidence. Browser captures identify the run in which they were observed.

The **Browser Regression** pack captures observed results for a browser scenario. The
**Release Day** pack drafts notes and pauses for review. It has a Friday 10:00 schedule
you can enable and change to your time zone.

### Run ticket delivery

Open a ticket with a local Git project and choose **Run delivery**. On first use, select a
specific provider and model for scoping and implementation, one to three reviewers, and one
to three QA agents. Enter the project's test command and choose how many attempts to allow.
**Save and run** keeps these defaults for future tickets in the project. The gear beside
**Run delivery** edits the defaults. Active runs keep the settings they started with.

Delivery records the problem, scope, and acceptance criteria under the ticket's **Work** tab.
After implementation, each reviewer gives an independent assessment. The original
implementation chat replies to those findings, then the reviewers see that reply and each
other's observations before giving their decisions. Changes requested at review send the work
back to the implementation chat. Once reviewers pass, Marika runs the project command and each
QA agent reports what it tested. Failed checks or QA findings send the ticket through another
implementation and review round until it passes or reaches the configured attempt limit.

The run has no stage approval prompts. With **Bypass prompts on Codex and Claude** enabled,
Codex and Claude use their existing Bypass mode. Gemini follows its own provider permissions.
Agents share a managed worktree, and Marika checks that only the implementation stages change
source. A completed run attaches its checked work to the ticket. You can review the changes
and prepare a PR through the existing ticket actions.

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
