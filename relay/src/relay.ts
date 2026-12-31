import type { Server, ServerWebSocket } from "bun";
import { Limiter, limiterKey } from "./limiter";
import { type Envelope, type Role, sameHash, sha256, Store } from "./store";

const MINUTE = 60_000, DAY = 86_400_000;

export const defaultLimits = {
  codeTtlMs: 10 * MINUTE,
  envelopeTtlMs: 7 * DAY,
  blobTtlMs: 7 * DAY,
  envelopeBytes: 256 * 1024,
  queuedEnvelopes: 2000,
  blobBytes: 15 * 1024 * 1024,
  roomBlobBytes: 500 * 1024 * 1024,
  claimsPerMinute: 10,
  failedAuthPerMinute: 30,
  failedSecretPerMinute: 10,
  liveFrameBytes: 512 * 1024,
  /** Ten times what the pictures need, so only a client that has gone wrong gets here. */
  liveBytesPerSecond: 2 * 1024 * 1024,
};
export type Limits = typeof defaultLimits;

export interface RelayOptions {
  secret: string;
  port: number;
  dataDir: string;
  /** Take the client address from X-Forwarded-For. Only behind a proxy that sets it. */
  trustProxy?: boolean;
  limits?: Partial<Limits>;
  /** Seconds without any sign of life before a socket is closed. Pings go out automatically before that. */
  socketIdleSeconds?: number;
  cleanupIntervalMs?: number;
  now?: () => number;
  log?: (line: string) => void;
}

/** One WebSocket. `sent` is the highest cursor written to it. */
interface Connection {
  room: string;
  role: Role;
  tokenHash: Uint8Array;
  sent: number;
  /** Set on the second socket of a role, which only forwards pictures. */
  live?: LiveState;
}
interface LiveState {
  /** Pictures for this phone were left out, and the ones after them refer to those. */
  needsKey: boolean;
  leftOut: number;
  /** Bytes received from this socket since `secondAt`. */
  bytes: number;
  secondAt: number;
}
type Socket = ServerWebSocket<Connection>;

const CLOSE_REPLACED = 4000, CLOSE_REVOKED = 4001, CLOSE_SHUTDOWN = 1001;
/** Stop reading the queue for a socket while this much is still unsent. */
const HIGH_WATER_BYTES = 1024 * 1024;
/** With more than this unsent, pictures for the phone are left out. The Mac holds back much earlier by itself. */
const LIVE_WATER_BYTES = 256 * 1024;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const peerOf = (role: Role): Role => (role === "mac" ? "phone" : "mac");

const errorNames = {
  400: "bad_request", 401: "unauthorized", 404: "not_found", 409: "exists",
  413: "too_large", 429: "rate_limited", 500: "internal", 507: "storage_full",
} as const;
const fail = (status: keyof typeof errorNames) => Response.json({ error: errorNames[status] }, { status });
const isDiskFull = (e: unknown) => ["ENOSPC", "EDQUOT", "SQLITE_FULL"].includes((e as { code?: string })?.code ?? "");

export function startRelay(options: RelayOptions) {
  const now = options.now ?? Date.now;
  const log = options.log ?? (() => {});
  const limits: Limits = { ...defaultLimits, ...options.limits };
  const store = new Store(options.dataDir, limits, now);
  const secretHash = sha256(options.secret);
  const claims = new Limiter(limits.claimsPerMinute, MINUTE, now);
  const failedAuth = new Limiter(limits.failedAuthPerMinute, MINUTE, now);
  const failedSecret = new Limiter(limits.failedSecretPerMinute, MINUTE, now);
  const rooms = new Map<string, Partial<Record<Role, Socket>>>();
  /** Apart from `rooms`: whoever is only here does not count as online. */
  const liveRooms: typeof rooms = new Map();
  let hasWarnedAboutProxy = false;

  // HTTP

  function clientKey(req: Request, server: Server<Connection>): string {
    const forwarded = req.headers.get("x-forwarded-for");
    if (forwarded && options.trustProxy) {
      // The last entry is the one our own proxy added; the ones before it can be made up by the client.
      const last = forwarded.split(",").at(-1)!.trim();
      if (last) return limiterKey(last);
    } else if (forwarded && !hasWarnedAboutProxy) {
      hasWarnedAboutProxy = true;
      log("X-Forwarded-For ignored; set ERA_TRUST_PROXY=1 if a reverse proxy is in front");
    }
    return limiterKey(server.requestIP(req)?.address ?? "unknown");
  }

  const bearer = (req: Request) => /^Bearer ([A-Za-z0-9_\-.~+/]+=*)$/i.exec(req.headers.get("authorization") ?? "")?.[1] ?? null;

  /**
   * A valid token always passes, so a revoked phone that keeps retrying cannot lock out the Mac behind the same address.
   * An unknown room looks the same as a wrong token.
   */
  function authorize(req: Request, server: Server<Connection>, room: string): { role: Role; token: string } | Response {
    const token = bearer(req);
    const role = token && UUID.test(room) ? store.roleOf(room, token) : null;
    if (token && role) return { role, token };
    return fail(failedAuth.hit(clientKey(req, server)) ? 401 : 429);
  }

  async function handle(req: Request, server: Server<Connection>): Promise<Response | undefined> {
    const path = new URL(req.url).pathname;
    if (path === "/healthz" && req.method === "GET") return store.isHealthy() ? Response.json({ ok: true }) : fail(500);
    if (path === "/v1/rooms" && req.method === "POST") return createRoom(req, server);

    const whole = /^\/v1\/rooms\/([^/]+)$/.exec(path)?.[1];
    if (whole !== undefined && req.method === "DELETE") {
      const auth = authorize(req, server, whole);
      if (auth instanceof Response) return auth;
      return auth.role === "mac" ? deleteRoom(whole) : fail(401);
    }

    const match = /^\/v1\/rooms\/([^/]+)\/(?:(code|claim|ws|live)|blobs\/([^/]+))$/.exec(path);
    if (!match) return fail(404);
    const [, room, action, blob] = match as unknown as [string, string, string?, string?];

    if (action === "claim" && req.method === "POST") return claim(req, server, room);
    if (action === "code" && req.method === "POST") {
      const auth = authorize(req, server, room);
      if (auth instanceof Response) return auth;
      return auth.role === "mac" ? Response.json({ code: store.newCode(room) }) : fail(401);
    }
    if ((action === "ws" || action === "live") && req.method === "GET") {
      const auth = authorize(req, server, room);
      if (auth instanceof Response) return auth;
      const data: Connection = { room, role: auth.role, tokenHash: sha256(auth.token), sent: 0 };
      if (action === "live") data.live = { needsKey: false, leftOut: 0, bytes: 0, secondAt: 0 };
      return server.upgrade(req, { data }) ? undefined : fail(400);
    }
    if (blob !== undefined && ["PUT", "GET", "DELETE"].includes(req.method)) {
      const auth = authorize(req, server, room);
      if (auth instanceof Response) return auth;
      return UUID.test(blob) ? handleBlob(req, room, blob) : fail(400);
    }
    return fail(404);
  }

  function createRoom(req: Request, server: Server<Connection>): Response {
    const key = clientKey(req, server);
    if (failedSecret.isBlocked(key)) return fail(429);
    const secret = /^Bearer (.+)$/i.exec(req.headers.get("authorization") ?? "")?.[1];
    if (!secret || !sameHash(secretHash, sha256(secret))) {
      failedSecret.hit(key);
      return fail(401);
    }
    log("room created");
    return Response.json(store.createRoom());
  }

  function deleteRoom(room: string): Response {
    store.deleteRoom(room);
    revoke(room, "mac");
    revoke(room, "phone");
    log("room deleted");
    return new Response(null, { status: 204 });
  }

  async function claim(req: Request, server: Server<Connection>, room: string): Promise<Response> {
    if (!claims.hit(clientKey(req, server))) return fail(429);
    const size = bodySize(req);
    if (size === null) return fail(400);
    if (size > 1024) return fail(413);
    let code: unknown;
    try { code = (await req.json() as { code?: unknown } | null)?.code; } catch { return fail(400); }
    if (typeof code !== "string" || !code) return fail(400);
    const phoneToken = UUID.test(room) ? store.claim(room, code) : null;
    if (!phoneToken) return fail(404);
    revoke(room, "phone");
    log("phone paired");
    return Response.json({ phoneToken });
  }

  async function handleBlob(req: Request, room: string, id: string): Promise<Response> {
    if (req.method === "DELETE") {
      store.deleteBlob(room, id);
      return new Response(null, { status: 204 });
    }
    if (req.method === "GET") {
      const path = store.findBlob(room, id);
      if (!path) return fail(404);
      return new Response(Bun.file(path), {
        headers: { "Content-Type": "application/octet-stream", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" },
      });
    }
    const size = bodySize(req);
    if (size === null) return fail(400);
    if (size > limits.blobBytes) return fail(413);
    switch (await store.putBlob(room, id, size, async () => new Uint8Array(await req.arrayBuffer()))) {
      case "stored": return new Response(null, { status: 204 });
      case "exists": return fail(409);
      case "full": return fail(507);
    }
  }

  // WebSocket

  const isCurrent = (ws: Socket) => (ws.data.live ? liveRooms : rooms).get(ws.data.room)?.[ws.data.role] === ws;
  const send = (ws: Socket, frame: object) => ws.send(JSON.stringify(frame));

  function tellPeer(ws: Socket, online: boolean) {
    const peer = rooms.get(ws.data.room)?.[peerOf(ws.data.role)];
    if (peer) send(peer, { t: "peer", online });
  }

  /** Forgets a socket; from now on nothing it does has an effect. */
  function detach(ws: Socket) {
    if (!isCurrent(ws)) return;
    const { room, role } = ws.data;
    const pair = rooms.get(room)!;
    delete pair[role];
    tellPeer(ws, false);
    if (!pair.mac && !pair.phone) rooms.delete(room);
    log(`${role} disconnected room=${room.slice(0, 8)}`);
  }

  /** Closes both sockets of a role whose token no longer counts. */
  function revoke(room: string, role: Role) {
    for (const ws of [rooms.get(room)?.[role], liveRooms.get(room)?.[role]]) {
      if (!ws) continue;
      if (ws.data.live) detachLive(ws); else detach(ws);
      ws.close(CLOSE_REVOKED, "revoked");
    }
  }

  function attach(ws: Socket) {
    const { room, role } = ws.data;
    const pair = rooms.get(room) ?? {};
    rooms.set(room, pair);
    const old = pair[role];
    pair[role] = ws;
    old?.close(CLOSE_REPLACED, "replaced");
    log(`${role} ${old ? "reconnected" : "connected"} room=${room.slice(0, 8)}`);
    send(ws, { t: "hello", peer: !!pair[peerOf(role)] });
    if (!old) tellPeer(ws, true);
    pump(ws);
  }

  /**
   * The only place that delivers. It always reads the stored queue, in order, from where this socket stopped,
   * so a new envelope can never overtake an older one. A slow socket continues in `drain`.
   */
  function pump(ws: Socket) {
    const c = ws.data;
    while (isCurrent(ws)) {
      const batch = store.nextEnvelopes(c.room, c.role, c.sent, 16);
      if (!batch.length) return;
      for (const { cursor, json } of batch) {
        if (ws.getBufferedAmount() >= HIGH_WATER_BYTES) return;
        if (ws.send(`{"t":"msg","cursor":${cursor},"env":${json}}`) === 0) return;
        c.sent = cursor;
      }
    }
  }

  function receive(ws: Socket, raw: string | Buffer) {
    // With the id the sender knows which envelope to drop or to repeat.
    const refuse = (code: string, id?: string) => { send(ws, { t: "error", code, id }); };
    let frame: { t?: unknown; cursor?: unknown; env?: Record<string, unknown> } | null;
    try { frame = typeof raw === "string" ? JSON.parse(raw) : null; } catch { return refuse("bad_request"); }

    if (frame?.t === "ack") {
      const cursor = frame.cursor;
      if (!Number.isSafeInteger(cursor)) return refuse("bad_request");
      // Never past what this socket got, or a wrong ack would delete unseen envelopes.
      store.acknowledge(ws.data.room, ws.data.role, Math.min(cursor as number, ws.data.sent));
      return;
    }
    if (frame?.t !== "send") return refuse("bad_request");

    const env = frame.env;
    if (typeof env !== "object" || env === null || !Number.isSafeInteger(env.v) || !Number.isSafeInteger(env.seq)
      || !Number.isSafeInteger(env.expiresAt) || typeof env.box !== "string"
      || typeof env.id !== "string" || !/^[A-Za-z0-9-]{1,64}$/.test(env.id)) return refuse("bad_request");
    if (env.from !== ws.data.role) return refuse("wrong_role", env.id);
    const json = JSON.stringify(env);
    if (Buffer.byteLength(json) > limits.envelopeBytes) return refuse("too_large", env.id);

    let result: ReturnType<Store["addEnvelope"]>;
    try {
      result = store.addEnvelope(ws.data.room, env as unknown as Envelope, json);
    } catch (e) {
      if (!isDiskFull(e)) throw e;
      return refuse("storage_full", env.id);
    }
    if (result === "full") return refuse("queue_full", env.id);
    send(ws, { t: "sent", id: env.id });
    const peer = rooms.get(ws.data.room)?.[peerOf(ws.data.role)];
    if (result === "stored" && peer) pump(peer);
  }

  // Live pictures: forwarded from memory, never stored

  function attachLive(ws: Socket) {
    const { room, role } = ws.data;
    const pair = liveRooms.get(room) ?? {};
    liveRooms.set(room, pair);
    const old = pair[role], peer = pair[peerOf(role)];
    pair[role] = ws;
    old?.close(CLOSE_REPLACED, "replaced");
    log(`${role} live ${old ? "reconnected" : "connected"} room=${room.slice(0, 8)}`);
    send(ws, { t: "live", peer: !!peer });
    // Also when it takes the place of an older socket: the new one has no picture to go on from.
    if (peer) send(peer, { t: "live", peer: true });
  }

  function detachLive(ws: Socket) {
    if (!isCurrent(ws)) return;
    const { room, role } = ws.data, { leftOut } = ws.data.live!;
    const pair = liveRooms.get(room)!, peer = pair[peerOf(role)];
    delete pair[role];
    if (peer) send(peer, { t: "live", peer: false }); else liveRooms.delete(room);
    log(`${role} live disconnected room=${room.slice(0, 8)}${leftOut ? ` left out=${leftOut}` : ""}`);
  }

  function forward(ws: Socket, raw: string | Buffer) {
    const { room, role } = ws.data, from = ws.data.live!;
    const peer = liveRooms.get(room)?.[peerOf(role)];
    if (typeof raw === "string" || !raw.length || raw.length > limits.liveFrameBytes || !peer) return;
    if (Math.abs(now() - from.secondAt) >= 1000) { from.secondAt = now(); from.bytes = 0; }
    from.bytes += raw.length;
    const isTooMuch = from.bytes > limits.liveBytesPerSecond;
    // What the phone sends are confirmations, and none of them needs another one.
    if (role === "phone") {
      if (!isTooMuch) peer.sendBinary(raw);
      return;
    }
    const to = peer.data.live!, isKey = (raw[0]! & 1) === 1;
    if (isTooMuch || peer.getBufferedAmount() > LIVE_WATER_BYTES || (to.needsKey && !isKey)) {
      to.needsKey = true;
      to.leftOut++;
      return;
    }
    to.needsKey = false;
    peer.sendBinary(raw);
  }

  /** The line is free again after pictures were left out. When the Mac is told again that the phone is here, it begins with a key frame. */
  function resumeLive(phone: Socket) {
    if (!isCurrent(phone) || !phone.data.live!.needsKey || phone.getBufferedAmount() > 0) return;
    const mac = liveRooms.get(phone.data.room)?.mac;
    if (mac) send(mac, { t: "live", peer: true });
  }

  const server = Bun.serve<Connection>({
    port: options.port,
    development: false,
    // Without this a second process silently shares the port in production mode.
    reusePort: false,
    idleTimeout: 60,
    // Refused by us with a JSON error; this is only the outer bound.
    maxRequestBodySize: limits.blobBytes * 2,
    async fetch(req, server) {
      try {
        return await handle(req, server);
      } catch (e) {
        // An aborted upload is the client's doing, and nobody is left to read the answer.
        if (req.signal.aborted) return fail(400);
        log(`request failed: ${(e as Error)?.name} ${(e as { code?: string })?.code ?? ""}`);
        return fail(isDiskFull(e) ? 507 : 500);
      }
    },
    websocket: {
      // Larger than an envelope may be: the sender gets an error instead of a dropped connection.
      maxPayloadLength: 4 * 1024 * 1024,
      idleTimeout: options.socketIdleSeconds ?? 45,
      sendPings: true,
      backpressureLimit: 8 * 1024 * 1024,
      closeOnBackpressureLimit: true,
      perMessageDeflate: false,
      open(ws) {
        // The phone may have been replaced between the request and now.
        const { room, tokenHash, role } = ws.data;
        if (!store.isToken(room, role, tokenHash)) return ws.close(CLOSE_REVOKED, "revoked");
        if (ws.data.live) attachLive(ws); else attach(ws);
      },
      message(ws, raw) {
        if (!isCurrent(ws)) return;
        if (ws.data.live) return forward(ws, raw);
        try {
          receive(ws, raw);
        } catch (e) {
          log(`message failed: ${(e as Error)?.name} ${(e as { code?: string })?.code ?? ""}`);
          send(ws, { t: "error", code: isDiskFull(e) ? "storage_full" : "internal" });
        }
      },
      drain(ws) { if (ws.data.live) resumeLive(ws); else pump(ws); },
      close(ws) { if (ws.data.live) detachLive(ws); else detach(ws); },
    },
  });

  const cleanupTimer = setInterval(() => {
    for (const l of [claims, failedAuth, failedSecret]) l.purge();
    try { store.cleanup(); } catch (e) { log(`cleanup failed: ${(e as Error)?.name}`); }
  }, options.cleanupIntervalMs ?? 10 * MINUTE);

  let stopping: Promise<void> | null = null;
  return {
    port: server.port!,
    /** Lets running requests finish for a few seconds. Safe to call twice. */
    stop: () => stopping ??= (async () => {
      clearInterval(cleanupTimer);
      const sockets = [...rooms.values(), ...liveRooms.values()].flatMap((r) => [r.mac, r.phone]).filter((ws) => !!ws);
      rooms.clear();
      liveRooms.clear();
      for (const ws of sockets) ws.close(CLOSE_SHUTDOWN, "restarting");
      // The promise of `stop()` does not resolve in Bun 1.3 once a WebSocket was open, so look for ourselves.
      void server.stop();
      let left = 100;
      do await Bun.sleep(50); while (server.pendingRequests > 0 && --left > 0);
      void server.stop(true);
      store.close();
    })(),
  };
}

/**
 * Declared body size; null when missing. Such "chunked" bodies are refused without reading them:
 * Bun 1.3.10 can spin forever, blocking the whole process, when one is large.
 */
function bodySize(req: Request): number | null {
  const n = req.headers.get("content-length");
  return n !== null && /^\d+$/.test(n) && !req.headers.has("transfer-encoding") ? Number(n) : null;
}
