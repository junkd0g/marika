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
- **Connection:** see connection status or remove the phone's saved connection.

Plans and structured questions still require the Mac. History is bounded to recent text/tool
activity; image attachments are not transferred yet. There is no push notification service.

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
