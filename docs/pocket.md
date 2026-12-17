# Marika Pocket

Marika Pocket is a native iPhone companion for the Mac app. It shows shared projects,
conversations, agent activity and tool approvals. Messages go to the same agent session on
the Mac; the phone does not need another AI provider key.

## Connect from any network

Internet mode uses an outbound connection from both devices to a small relay. The phone can
use cellular, another Wi-Fi network, or the same network. The Mac does not need an open router
port or a public listener. Marika must stay open and online to run its local agents.

A deployed relay is required. This repository includes the [Cloudflare Worker relay](../Services/PocketRelay/README.md),
but no shared production endpoint or hosting account is bundled with the app.

1. Deploy the relay in an owned account and set its `RELAY_ACCESS_KEY` secret.
2. In **Marika → Settings → Pocket**, enable Pocket, select **Internet relay**, and save the
   relay's `wss://` address and access key.
3. Choose the projects to share, then scan the QR code with your iPhone Camera or paste its
   pairing link into Pocket.

Pairing uses a five-minute, single-use channel. After pairing, both apps switch to a different
private channel and encryption key, then close the pairing channel. Treat pairing codes as secrets;
anyone who sees a valid code can attempt to pair. Re-pairing or revoking a phone rotates the private
room and key. Credentials stay in Keychain.

All Pocket requests and responses are encrypted end to end with AES-GCM. The relay only forwards
routing identifiers and ciphertext. Authenticated timestamps and durable mutation claims protect
against replay, including after a Mac restart. The relay separately authenticates connections;
it never receives the Pocket decryption key or plaintext agent messages. It may observe normal
connection metadata and message sizes.

The Mac reconnects with backoff after a network interruption. The iPhone reconnects on the next
request, keeps failed text available, and does not automatically replay an uncertain mutation.
An offline Mac is shown explicitly. Only selected projects are exposed, and existing agent
permission modes still apply.

Open conversations receive live updates as the agent writes. The Mac waits for transcript or
activity changes and returns only changed message bodies, with an eight-second idle heartbeat.
Partial answers are visible before the turn finishes, alongside agent activity and tool approvals.
Your outgoing message appears immediately, then reconciles with the Mac's saved message. The
conversation follows new replies until you scroll up; **Latest** returns to the current reply.
Older Mac builds use frequent polling as a compatibility fallback.

**Direct local network** remains an optional mode for local development. It uses pinned TLS and
requires a reachable LAN address; it is not the default remote-access solution.

## Use

- **Projects:** open a conversation or start a new one in a shared project.
- **Conversation:** read recent messages and tool activity, send a message when the agent is
  idle, stop a running agent, and allow once or deny a pending tool approval.
- **Activity:** open running agents and conversations waiting for input.
- **Runs:** inspect steps and check output, approve paused workflows, retry failed or
  interrupted work, and stop active runs. Decisions require the same run state you reviewed.
- **Connection:** see connection status or remove the phone's saved connection.

Use **Review** in a conversation to inspect its saved plans, workflow checks and the diff in
an idle agent's worktree. An approval card can open a plan or structured questions on the phone.
Plan approval keeps the provider's existing permission mode. Larger plans can be reviewed on
the Mac. History is bounded to recent text and tool activity. The phone still uses an online
Mac for these operations.

## Pair with a workflow runner

On the runner Mac, start the [workflow host](engineering-tools.md#run-a-workflow-host) with
`--pair-pocket`. Paste the printed link into Pocket within five minutes. For local network
pairing, keep the Mac’s LAN address stable. The runner uses port 8769 by default. Set
`pocketHost` and `pocketPort` in the profile to use a specific private interface and port.
For Internet pairing, set `MARIKA_RUNNER_RELAY_URL` to your
relay’s WSS address and supply its access key on stdin when starting with `--pair-pocket`.
On later starts, omit `--pair-pocket` and use the same state directory. The runner reconnects
with its own Keychain records and keeps the Mac app’s Pocket connection separate.

For alerts while Pocket is closed, sign the iOS app with a provisioning profile that includes
Push Notifications. Set `CODE_SIGN_ENTITLEMENTS` to `MarikaPocket/MarikaPocketPush.entitlements`
and set `MARIKA_POCKET_APS_ENVIRONMENT` to `development` or `production` for that profile.
Set these variables in the runner’s environment:

- `MARIKA_POCKET_APNS_KEY_FILE` points to an absolute path to your Apple APNs signing key.
- `MARIKA_POCKET_APNS_KEY_ID` and `MARIKA_POCKET_APNS_TEAM_ID` identify that key and Apple team.
- `MARIKA_POCKET_APNS_TOPIC` matches Pocket’s signed bundle ID.
- `MARIKA_POCKET_APNS_ENVIRONMENT=production` targets production APNs. The default is the sandbox.

Enable **Approval alerts** under **Runs** on your phone. Alerts carry a generic message and
omit project names, run data and approval details. You review and approve in Pocket.

## Development

The iOS project is `Apps/MarikaPocket/MarikaPocket.xcodeproj`. Protocol and relay code are shared
with the Mac from `Sources/MarikaCore/Model/PocketProtocol.swift` and `Services/PocketRelay.swift`.
The development bundle identifier is retained so installations replace the earlier demo in place.
The Home Screen name is **Marika Pocket**.

Use a signing team for a physical iPhone. Simulator builds need generated Keychain entitlements;
do not disable signing for Pocket. Ad-hoc simulator signing is enough.

`PocketRelayTests` checks authenticated encryption, tampering, expiry and durable replay claims.
With `MARIKA_RELAY_TEST_URL` and `MARIKA_RELAY_TEST_KEY`, it also exercises the actual relay's
request/response routing, access control, room isolation and duplicate handling. The desktop
`pocketCheck` debug fixture has a `relay` phase that tests ephemeral pairing, private-channel
upgrade, message delivery and revocation through real session controllers with a mock agent.

For trusted USB installation, the signed Mac executable supports:

- `Marika --configure-pocket-relay WSS_URL ACCESS_KEY_FILE` to save a deployed relay's credentials.
- `Marika --prepare-pocket-device OUTPUT_JSON PROJECT_UUID` to prepare a Keychain-backed phone
  configuration and share that project on the next normal desktop launch.

Transfer `OUTPUT_JSON` into the phone app's Documents folder as `MarikaConnection.json`. The phone
imports it into Keychain and removes the file. Treat temporary credential files as secrets and
remove them from the Mac after transfer. No credential is compiled into the iOS binary.
