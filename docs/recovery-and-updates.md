# Saved work, recovery and updates

[← Back to Marika](../README.md)

Marika saves workspace metadata, conversations and drafts locally. Recovery actions preserve damaged data for inspection instead of silently replacing it.

## Saved work and recovery

Unsent prompts and image attachments are saved automatically and restored when you reopen the
app. Use the sidebar to find and switch projects. Each project opens its own conversation.
If an edited file has disappeared or become unreadable, its saved draft stays editable and can
be saved as a copy. Workspace and transcript files have a last good backup; Marika recovers it
automatically when possible and keeps damaged originals for inspection. Storage errors appear
at the top of the window with **Open Saved Data** and **Try Again**. Failed saves remain pending.
New sessions offer starting prompts you can review before sending. Account and billing changes
take effect after any active turn finishes, so changing settings doesn't cut off your agent.

## Checkpoints, runtime debugging and artifacts

The workspace tools menu includes **Checkpoints**, **Runtime Debugging**, and **Plans and Artifacts**.
Checkpoints capture saved files before an agent turn and compare them after it finishes. Restore
refuses to overwrite later edits or unsaved editor drafts. It restores code only, leaving chat,
commits, and Git's index intact. Git-ignored files and symlinks are excluded, with limits of 5 MB
per file and 100 MB per snapshot. The latest 12 completed snapshots per project are retained.

Runtime Debugging runs a reproduction command for up to two minutes, saves its exit status and
bounded output, and can hand the evidence to the project agent for diagnosis and verification.
Plans and Artifacts stores agent-authored plans and reports, review comments anchored to lines,
and screenshot sequences of agent browser actions. **Draft plan** starts a read-only planning
agent; **Approve and implement** continues it in the standard approval mode. Artifacts can be
reviewed across projects without putting chats in the sidebar. Agent claims in reports still
need to be assessed against their recorded evidence.

## Version information and updates

**QA → Release → Release Center** checks the current Git commit and its GitHub Actions jobs.
Use a clean checkout and the workflow that publishes the `verified-macos-app` artifact and
contains passing **Signed package checks** and **Release readiness** jobs. Enter a version tag
that matches the packaged app and review the saved release notes. Set the version in the
candidate commit before CI builds the archive. **Prepare GitHub draft** checks the archive’s
source metadata, attaches its checksum, and saves the draft details in Marika. After you confirm
**Publish preview…**, Marika checks the target, notes, version tag and both asset hashes again.

**Marika → About Marika** identifies the running copy using its version, build channel,
build date, source revision, and location. Use **Reveal in Finder** to find that copy or
**Copy Build Info** when reporting a problem. Packaged builds include a source revision when
built from a Git checkout, and identify builds made with local modifications.

Marika checks for updates on launch and shows a banner when a newer version or build is available.
Choose **Download Update** to get the compatible Mac ZIP from marika.app. After downloading, quit
Marika, unzip the archive, and replace **Marika.app** in Applications. **Later** dismisses the
banner for the current launch. **Marika → Check for Updates…** and **Settings → Updates** show the
installed build and let you retry a check.

Direct-distribution builds configured with a signed feed use Sparkle for **Download and Install…**.
Sparkle verifies the archive and feed. Marika checks for working agents and unsaved editor
documents before allowing a restart. The Mac App Store manages updates to its edition.
