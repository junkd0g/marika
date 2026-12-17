# Pocket relay

Cloudflare Worker and Durable Object that route **encrypted** Pocket messages between outbound
Mac and iPhone WebSocket connections. No inbound Mac port or shared Wi-Fi is required. The
service does not receive the end-to-end encryption key or plaintext Pocket credentials/messages.

Each deployment requires a high-entropy `RELAY_ACCESS_KEY` secret (at least 32 characters).
All WebSocket upgrades require that key. It is separate from the AES-GCM encryption key,
which is generated on the Mac and transferred to the phone by QR or trusted USB pairing.

## Deploy to an owned account

```sh
npm ci
npx wrangler login
npx wrangler secret put RELAY_ACCESS_KEY
npm run deploy
```

Use a cryptographically generated value for the relay secret. Do not commit it or put it in
`wrangler.jsonc`. Configure the resulting `wss://…workers.dev` address and that access key in
Marika's Pocket settings, then pair the phone again. Use a permanent owned deployment; temporary
preview deployments are not a production endpoint.

The Worker permits one Mac and up to four phone connections per random room. It validates frame
roles and bounds message sizes. Durable Object hibernation avoids keeping an active application
instance just for idle sockets. It stores no messages and turns off application observability.
Standard infrastructure metadata may still be visible to the hosting provider.

## Verify locally

Create a gitignored `.dev.vars` with a disposable test `RELAY_ACCESS_KEY`, then:

```sh
npm run dev
```

In the repository root, set `MARIKA_RELAY_TEST_URL=ws://127.0.0.1:8787` and
`MARIKA_RELAY_TEST_KEY` to that test secret, then run
`swift test --no-parallel --filter PocketRelayTests`. Loopback `ws://` is only accepted by the
explicit test constructor; real pairing requires `wss://`.

The tests cover ciphertext confidentiality, tampering, authentication, room isolation,
duplicate delivery and actual Mac-to-phone request/response transport.
