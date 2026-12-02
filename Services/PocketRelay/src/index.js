// This service only routes authenticated ciphertext. It has no Pocket decryption key.
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/health") return new Response("Marika relay ready\n");
    const match = /^\/connect\/([a-f0-9]{32})$/.exec(url.pathname);
    if (!match || request.method !== "GET" || request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Not found", { status: 404 });
    }
    if (!env.RELAY_ACCESS_KEY || env.RELAY_ACCESS_KEY.length < 32) return new Response("Relay is not configured", { status: 503 });
    if (!(await authorized(request.headers.get("Authorization"), env.RELAY_ACCESS_KEY))) return new Response("Unauthorized", { status: 401 });
    const role = url.searchParams.get("role");
    if (role !== "desktop" && role !== "phone") return new Response("Invalid role", { status: 400 });
    const id = env.POCKET_ROOMS.idFromName(match[1]);
    return env.POCKET_ROOMS.get(id).fetch(request);
  }
};

async function authorized(header, key) {
  if (!header || header.length > 1024) return false;
  const encoder = new TextEncoder();
  const [actual, expected] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(header)),
    crypto.subtle.digest("SHA-256", encoder.encode("Bearer " + key))
  ]);
  const a = new Uint8Array(actual), b = new Uint8Array(expected);
  let difference = 0;
  for (let i = 0; i < a.length; i++) difference |= a[i] ^ b[i];
  return difference === 0;
}

export class PocketRoom {
  constructor(state) { this.state = state; }
  async fetch(request) {
    const role = new URL(request.url).searchParams.get("role");
    if (role === "desktop") {
      for (const socket of this.state.getWebSockets("desktop")) socket.close(1000, "Desktop reconnected");
    } else if (this.state.getWebSockets("phone").length >= 4) {
      return new Response("Too many clients", { status: 429 });
    }
    const pair = new WebSocketPair();
    this.state.acceptWebSocket(pair[1], [role]);
    pair[1].serializeAttachment({ role });
    return new Response(null, { status: 101, webSocket: pair[0] });
  }
  async webSocketMessage(socket, message) {
    const bytes = typeof message === "string" ? new TextEncoder().encode(message) : new Uint8Array(message);
    if (bytes.byteLength > 2100000) { socket.close(1009, "Message too large"); return; }
    let frame;
    try { frame = JSON.parse(new TextDecoder().decode(bytes)); } catch { socket.close(1007, "Invalid frame"); return; }
    const role = socket.deserializeAttachment()?.role;
    if (!/^[a-fA-F0-9-]{36}$/.test(frame.id ?? "") || typeof frame.data !== "string" || frame.data.length < 36 ||
        frame.kind !== (role === "desktop" ? "response" : "request")) {
      socket.close(1008, "Invalid frame"); return;
    }
    const peers = this.state.getWebSockets(role === "desktop" ? "phone" : "desktop");
    if (peers.length === 0 && role === "phone") {
      socket.send(JSON.stringify({ type: "status", status: "desktop-offline" }));
      return;
    }
    for (const peer of peers) {
      try { peer.send(message); } catch { peer.close(1011, "Connection lost"); }
    }
  }
  async webSocketClose(socket) { this.notifyOffline(socket); }
  async webSocketError(socket) { this.notifyOffline(socket); }
  notifyOffline(socket) {
    if (socket.deserializeAttachment()?.role === "desktop" && this.state.getWebSockets("desktop").length === 0) {
      for (const phone of this.state.getWebSockets("phone")) {
        try { phone.send(JSON.stringify({ type: "status", status: "desktop-offline" })); } catch {}
      }
    }
  }
}
