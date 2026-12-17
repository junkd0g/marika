# Development, testing and releases

[← Back to Marika](../README.md)

Start with [CONTRIBUTING.md](../CONTRIBUTING.md) for the development workflow and [SECURITY.md](../SECURITY.md) for vulnerability reports.

## Build and check

Use macOS 15 or later and full Xcode 26.3 or newer. Go 1.24 or newer is needed for Go test-runner fixtures.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test --no-parallel
scripts/build-app.sh release
codesign --verify --deep --strict build/Marika.app
```

`swift run Marika` runs the app directly; a bundled build is preferable when checking signing,
Keychain access, icons and the browser helper.

## Architecture

```
Sources/
  MarikaCore/              Runtime protocols, storage and project services.
    Agents/
      AgentSession.swift   The protocol every agent implements
      Claude/              Claude Code CLI over stream-json
      Codex/               codex app-server over JSON-RPC
    Model/                 Transcript, diffs, approvals, events shared by all agents
    Services/              SessionController (events to transcript), git, Keychain, storage
    Support/               Subprocess handling, login-shell environment, JSON
  Marika/                  The SwiftUI app
  MarikaBrowserMCP/        Local MCP bridge to the browser and agent tasks
Tests/MarikaCoreTests/     Replays recordings of the real tools, plus stand-in Codex servers
```

To add an agent, implement `AgentSession` and translate its protocol into `AgentEvent`s. The UI
only ever sees those events.

## Test suites and native UI checks

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --no-parallel
```

The live suites drive your real, signed-in tools, using small models at low effort. The Codex suite
archives the threads it creates:

```bash
MARIKA_LIVE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LiveClaudeTests
```

```bash
MARIKA_LIVE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LiveCodexTests
```

`scripts/smoke.sh` runs the real app through one approved edit. Debug builds can follow a script of
UI steps, which is how the app was checked end to end. See `DebugDriver.swift`.

After a debug build, `python3 scripts/ui-smoke.py` checks the native tab controls, narrow-window
layout, multiline drafts, and hidden-composer safety without sending model requests. It saves
screenshots and a driver log in the temporary directory printed at the end.

`python3 scripts/ui-codex-style.py` checks the light and dark chat layouts, speed-control
visibility in narrow windows, and speed/effort persistence across restarts using mock agents.

`python3 scripts/ui-spaces.py` checks space creation, appearance editing, scoped project lists,
switching with active agents and unsaved drafts, space removal, and restoration after a restart.
It uses temporary data and mock agents, and captures light and dark layouts.

`python3 scripts/ui-project-tabs.py` checks the single-row header with a narrow inspector,
opening, reusing and closing project tool tabs, split cleanup, per-project tab restoration,
and preservation of active agents and unsaved files.

`python3 scripts/ui-browser-access.py` verifies default access to external origins, explicit opt-out,
bridge gating, project-file boundaries and persistence through an app restart, using isolated data
without contacting an external website. Add `--prepare` for a native review fixture.

`python3 scripts/ui-browser.py` uses a local HTTP fixture and isolated project data to check browser
menu actions and shortcut bindings, navigation, popups, tab closing/reopening, reordering, find,
zoom, bookmarks, history, downloaded file contents, failed and cancelled download retries, favicons,
and project website-data isolation/removal. Download destinations are injected through a debug-only
hook. `python3 scripts/ui-browser.py --interactive` leaves an isolated test app and local server open
for native input checks. Pointer-based tab dragging and middle-click closing, split-pane Find shortcuts,
bookmark editing, native upload selection, JavaScript dialogs, and a real Save dialog were checked
through the running app. Trackpad back/forward gestures still require a physical hardware check.
It restarts the app to verify that cookies, local storage, tabs and bookmarks persist, and captures
the browser in dark and light appearances. It makes no AI requests.

`python3 scripts/ui-history-updates.py` checks cross-project message search, older-message jumps,
draft preservation, release notes and update states using fixtures. Add `MARIKA_LIVE_UPDATES=1`
to also check the public GitHub releases endpoint. The live request sends no AI prompts or
conversation data and is optional so routine UI checks can run offline.

`python3 scripts/ui-usage.py` checks the Usage dashboard with synthetic saved results, period
filters, token and cost charts, and restoration after restart. It captures wide and compact
layouts in light and dark appearances without making provider requests.

`python3 scripts/ui-recovery.py` checks deleted-file drafts, backup recovery, corrupt-data
protection, retrying failed transcript saves, and restoration of partial streaming output
after an exit without a shutdown save. It uses synthetic events and a mock agent.

`python3 scripts/ui-welcome.py` checks first-run state, switching the selected provider,
resuming incomplete setup after restart, retaining drafts, and exploring a project before
an agent is connected. Statuses and agent responses are synthetic; the test doesn't install
software or sign in to a real account.

`python3 scripts/ui-followups.py` checks the ready-agent suggestion, recovery of a saved browser
route by starting its configured preview, failed/retried/confirmed sign-in, and removal of the
empty native toolbar in windowed and full-screen layouts. Sign-in uses a synthetic Terminal
handoff and account status; no real account or credential is accessed.

`python3 scripts/ui-workflow.py` exercises the inline results actions and check details, runs a real
Swift fixture test suite, verifies outdated results after external and unsaved edits, reruns failed
and repaired code, checks freshness after restart, and rejects results changed during a run. It also
checks direct Changes navigation, an occupied preview port, and opening the preview with adjacent
logs. Light and dark compact captures and ordinary replies without result actions are covered.
It uses isolated data and synthetic agent output; no provider request is sent.

`python3 scripts/ui-space-content.py` exercises note blocks and ticket editing through native
controls, checks space isolation and archive/restore, and verifies autosave and section restoration
after restart. It uses local fixtures without a provider account.

Tickets can start an agent in their linked project with the description, selected space notes and
optional extra instructions. The Work tab keeps live activity, approvals, blockers, saved results,
changed paths and checks. Accept result marks the ticket Done only after successful work and any
existing checks pass for the current inputs. Isolated changes must be reviewed first. Changing
the ticket requirements or selected notes requires a new run; continuing an accepted agent
reopens the ticket. Saved results remain available when an agent chat is removed.

`python3 scripts/ui-ticket-work.py` tests guarded launch and save failures, scoped notes, pending
approvals, blockers, failed/repaired checks, two-way ticket navigation, acceptance and restart.
It also verifies isolated changes cannot be accepted before review and resuming older work reopens
the ticket. Agent events are synthetic; checks run against a real disposable Swift package.

`python3 scripts/ui-navigation-qa.py` checks Help and project navigation from Notes and Tickets,
disabled hidden-editor commands, single-line tab labels, and compact layouts with seven spaces.

`python3 scripts/ui-deep-workflows.py` checks creating and editing notes from search results,
native Return and Shift-Return behavior in text, list, checklist and code blocks,
returning from Knowledge search to the full library, and API success, HTTP failure, cancellation,
retry, project removal and shutdown. Requests use a disposable local HTTP server.

The project and workbench suites also cover editor history, local drafts, and blocked application
of agent changes over an unsaved file. The workbench then applies a non-overlapping change and
checks that the original draft survives a restart.

`python3 scripts/ui-attention.py` exercises inbox priority, space isolation, ticket/chat/check-result
routes, approval resolution, passing checks, accepted tickets, persistent dismissal and a new failure
after restart. It uses synthetic local agent events and isolated workspace data.

`python3 scripts/ui-note-tickets.py` uses native Unicode text selections to create linked tickets,
checks cancellation and save-failure rollback, preserves checklist state and source blocks, and
follows both directions of the link across restart. Light and dark compact captures are retained.

`python3 scripts/ui-checks.py` runs 18 suites: welcome, followups, workflow, Codex-style, smoke,
recovery, project-tabs, spaces, space-content, note-tickets, ticket-work, attention, navigation-qa, deep-workflows, projects, workbench, history-updates and browser
serially. It isolates editor preferences and saved data, disables CLI account probing, and
keeps fixture files, screenshots and logs in `build/ui-checks` (or `--artifacts PATH`).
The macOS GitHub Actions workflow runs these native UI checks after core tests and app-bundle
verification, and retains their diagnostics for seven days on failure. Live provider tests remain opt-in.

## Refresh the screenshots

Build the debug executable and capture a fresh demo workspace:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
python3 scripts/capture-readme.py
```

The script writes the three images used by the README into `docs/images/`. It launches the
real app with temporary projects, sample conversations, and a local browser preview. The
`MARIKA_DEMO=1` flag suppresses CLI account probing in debug builds. Demo data and editor
preferences are isolated, and no AI prompts are sent. Capture diagnostics stay in
`build/readme-capture.log`. Inspect all images before committing them.

### Feature-tour screenshots

The [screenshot tour](screenshots.md) also covers Chat/Agents status, the attention filter,
published reviews, and side-by-side and stacked workspaces. Prepare its sample data with:

```bash
python3 scripts/prepare-feature-tour.py
```

The command prints a launch command for the debug app with an isolated data directory, isolated
editor preferences, disabled CLI account probing and a local mock agent. It does not launch the
app or send prompts. An optional argument selects a new or empty destination directory; existing
files are never overwritten. Build the debug executable first, then run the printed command.

Navigate using the real app and capture its window with native screenshot controls. The
[image inventory](images/README.md) lists each view and destination filename. The review and task
results are preloaded examples, not model-generated evidence. Keep that distinction in captions.
Check each capture for readability and personal information before committing it.

For the split images, use the Code tab's directional context-menu actions with Chat selected.
These exercise the same layout action used by a drop, but a screenshot of the result does not
verify the mouse gesture. The current tab/split change passed 341 core tests and a release build;
physical drag-and-drop and the wheel-button event still require manual verification. Keep that
limitation in the change description until those checks have been completed.

## Signed app updates

Sparkle is pinned through SwiftPM and embedded, with its helper services, in the app bundle.
Local builds without update signing check marika.app’s download manifest for a compatible build.
The distributed preview starts Sparkle on launch. Sparkle verifies the feed and downloaded archive,
prepares the update in the background, and installs it when Marika quits. The **Check for Updates…**
command opens Sparkle for an immediate check and install. Archives and the appcast must use the
same Ed25519 signing key as the public key in the installed app.

After resolving the package, retrieve the release public key from the release machine’s Keychain:

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account marika-updates -p
```

Use the public key printed by that tool. Use a higher version and build number for each release:

```bash
MARIKA_VERSION=0.2.0 MARIKA_BUILD_NUMBER=2 \
MARIKA_UPDATE_FEED_URL=https://marika.app/downloads/appcast.xml \
MARIKA_UPDATE_PUBLIC_KEY='<your public key>' \
scripts/build-app.sh release
```

For distribution to other Macs, set `MARIKA_SIGNING_IDENTITY` to a Developer ID Application
identity and notarize the app before packaging it. The build script embeds and signs Sparkle's
framework and helper services, preserves their entitlements, and removes local SwiftPM search
paths from the packaged executable. Developer ID builds use hardened runtime and timestamping.

Prepare a signed archive and feed locally, supplying your Markdown release notes:

```bash
python3 scripts/package-update.py \
  --download-prefix https://github.com/junkd0g/marika/releases/download/v0.2.0/ \
  --notes /path/to/release-notes.md
```

The command verifies the archive against the public key embedded in the app and verifies the
signed appcast. It writes `build/update-release/Marika-0.2.0.zip` and `appcast.xml`; it does not
publish them. Attach the archive and appcast to the corresponding GitHub release. Once the archive
is public, publish the generated appcast unchanged at `https://marika.app/downloads/appcast.xml`.
Keep the private key in Keychain. CI can instead provide its path
with `--private-key-file`. No private signing key is embedded in the app or committed to Git.

`python3 scripts/test-update-package.py` verifies the packaging flow with an inert fixture app
and temporary keys, including mismatched-key and tampered-file rejection. CI runs this check
after building the app.

## Distribution

The website edition uses the developer’s local tools. For a public website release, set
`MARIKA_SIGNING_IDENTITY` to a Developer ID Application identity and `MARIKA_NOTARY_PROFILE`
to a configured notarytool keychain profile. Run `python3 scripts/package-mac.py --release`
in the marketing repository. Packaging waits for notarization, staples and validates the
ticket, checks Gatekeeper, and then writes the download manifest.

For local Store testing run `MARIKA_CHANNEL=store-prototype scripts/build-app.sh debug` and
`python3 scripts/ui-store-agent.py`. The prototype uses its own bundle identifier.
The Store edition includes a pinned Codex CLI, keeps its settings in the app container,
uses the browser for OpenAI sign-in, retains security-scoped grants for selected project
folders and uses the Mac App Store for updates. The test uses a loopback model fixture.

For a submission package set `MARIKA_CHANNEL=app-store`, `MARIKA_SIGNING_IDENTITY`
and `MARIKA_INSTALLER_IDENTITY` to the Mac distribution identities. If your team uses
a provisioning profile, set `MARIKA_PROVISIONING_PROFILE` to its path.
Run `scripts/build-app.sh release` to produce `build/app-store/Marika.pkg`. App Store
Connect needs the published privacy policy URL and a working review account for live
Codex sign-in. Validate provider login and project-folder reopening on a clean Mac.
The [Mac App Store submission guide](mac-app-review.md) includes listing copy, reviewer
steps and release-owner checks. The Store fixture exercises consent before sending,
an authorized chat turn and withdrawal of permission.

Set `MARIKA_APP_OUTPUT=/absolute/path/Marika.app` when running `scripts/build-app.sh release`
to build a separate bundle without replacing `build/Marika.app`. The destination must end in
`.app`. Development bundles are signed to run locally by default. If you set
`MARIKA_SIGNING_IDENTITY` for a development build, the script checks the certificate for revocation.

Build optional bundled Go tools with `scripts/install-editor-tools.sh` before packaging.
The script pins the tested gopls and Delve versions and installs them in `.tools/bin`.
See [provider runtime notes](subscriptions.md) when planning distribution.

## Recorded validation status

Historical live checks recorded during early development. These CLI versions are not installation requirements.

| Area | State |
| --- | --- |
| Claude Agent on a Claude plan | Tested end to end against the real CLI (v2.1.308) |
| Codex CLI sign-in | Tested end to end against real Codex (0.166.0-alpha.6) |
| Claude with an API key | Environment handling is unit tested. **Not yet run with a real key** |
| Sign-in through Terminal | **Not yet exercised**, because the test Mac was already signed in |

The agents have different safety controls, so read [approval modes](approval-modes.md) for
what each mode really does.

### Compatibility and visual regression gates

CI tests Xcode 26.3 on macOS 15 and Xcode 26.6 on macOS 26. A separate job builds and verifies the signed app and update package; another runs the isolated native workflows, including Design, import, containers and layouts. **Release readiness** fails unless all three gates succeed. Failed UI runs retain logs and screenshots. `DEVELOPER_DIR` is carried through to commands launched by Marika so the selected toolchain applies consistently.

Run `python3 scripts/ui-checks.py --artifacts /path/to/results` after a debug build. It retains the normal macOS temporary directory for WebKit/compiler subprocesses, then copies fixture screenshots and logs to the requested folder. No agent account is used by those fixture checks.

`python3 scripts/ui-iphone-development.py` checks native iPhone project creation, build UI,
device access gating and settings persistence with fixtures. The optional live Xcode check is
documented in [iPhone development](iphone-development.md#verification); it operates a simulator.

`Tests/Fixtures/DesignImport` contains runnable SwiftUI, Compose Desktop, HTML, React and Vue examples. Build Marika in debug mode, then run `python3 scripts/benchmark-design-import.py --source all --agent claude` for the opt-in live CLI benchmark. Add `--references-only` to render the fixtures without calling an agent. React and Vue use Node/npm, SwiftUI uses the macOS toolchain, and Compose Desktop uses a compatible JDK and Gradle (override Gradle with `MARIKA_BENCHMARK_GRADLE`). The benchmark generates a framework-specific reference, reports editable label coverage and file links, and exports the imported viewport and pixel difference image.

To rebuild the README gallery, run `scripts/capture-readme.py`, `scripts/capture-readme-extras.py`, then `scripts/capture-gallery.py --artifacts build/ui-checks --extras <printed-extras-directory>`. The gallery script requires every listed capture and writes `docs/screenshot-coverage.json`; it does not substitute generated mockups for missing screenshots.

The [2026-11-21 live benchmark](design-import-benchmark.json) covers five rendered frameworks. It found 15 editable fixture labels and 12 links to the expected source lines, with 0.41%–3.28% of viewport pixels differing. Each result covers one screen and viewport.

### QA workspace verification

After a debug build, run `python3 scripts/ui-workspace-evidence.py /path/to/node_modules/.bin/playwright` with Playwright Test and Chromium installed. The check runs a Marika-exported test with an intentional failure, imports the actual JSON report, saves and reloads its trace link, and verifies the linked ticket. It also captures a Kubernetes incident from a fixture and verifies that removing one project cancels only its debug task.

`swift test --filter 'QualityAssuranceTests|QABrowserActionTests|QAPlaywrightImportTests|ContainerIncidentTests'` checks draft ownership, case approval prerequisites,
historical run snapshots, Playwright export escaping, bug evidence, workspace persistence,
pixel comparisons, interrupted replays, release coverage freshness and browser actions against
real WebKit controls. `python3 scripts/ui-qa.py` checks the native app's case/run/ticket integration,
failed comparison invalidation, evidence limits and interrupted-replay restoration with disposable
data. It uses no agent calls.
`python3 scripts/ui-qa.py --prepare` prints paths for a disposable checkout fixture and driver,
for interactive review of recording, checkpoints, replay, screenshots and report export.

The README QA captures were taken through the real native UI in that fixture. The recorded
checkout journey passed its text checkpoint and unchanged-baseline comparison. A manual expired
discount failure was linked to a bug and exported with its screenshot. These are test-store
observations, not results from a production application.
