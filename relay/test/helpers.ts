import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { type RelayOptions, startRelay } from "../src/relay";

export const SECRET = "test-secret-test-secret-test";
export const MINUTE = 60_000, DAY = 86_400_000;

const cleanups: (() => unknown)[] = [];
export const onCleanup = (f: () => unknown) => { cleanups.push(f); };
export async function runCleanups() {
  while (cleanups.length) await cleanups.pop()!();
}

export function tempDir(): string {
  const dir = mkdtempSync(join(process.env.ERA_TEST_TMP ?? tmpdir(), "era-relay-"));
  onCleanup(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

/** A relay with its own data folder and a clock the test can move. */
export function relay(options: Partial<RelayOptions> = {}) {
  const clock = { offset: 0 };
  const logs: string[] = [];
  const dataDir = options.dataDir ?? tempDir();
  const r = startRelay({
    secret: SECRET, port: 0, now: () => Date.now() + clock.offset, log: (l) => logs.push(l), ...options, dataDir,
  });
  onCleanup(r.stop);
  return { ...api(`http://127.0.0.1:${r.port}`), stop: r.stop, port: r.port, dataDir, clock, logs };
}

export interface PairedRoom { room: string; macToken: string; code: string; phoneToken: string }

export function api(base: string) {
  const call = (method: string, path: string, token?: string | null, body?: BodyInit, headers: Record<string, string> = {}) =>
    fetch(base + path, { method, body, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...headers } });
  const createRoom = async () => (await (await call("POST", "/v1/rooms", SECRET)).json()) as Omit<PairedRoom, "phoneToken">;
  const claim = (room: string, code: unknown, headers?: Record<string, string>) =>
    call("POST", `/v1/rooms/${room}/claim`, null, JSON.stringify({ code }), headers);
  const pair = async (): Promise<PairedRoom> => {
    const r = await createRoom();
    const { phoneToken } = (await (await claim(r.room, r.code)).json()) as { phoneToken: string };
    return { ...r, phoneToken };
  };
  return { base, call, createRoom, claim, pair, connect: (room: string, token: string, path?: "live") => TestSocket.open(base, room, token, path) };
}

export async function errorOf(r: Response): Promise<[number, string]> {
  return [r.status, ((await r.json()) as { error: string }).error];
}

type Frame = { t: string; cursor?: number; env?: TestEnvelope; id?: string; peer?: boolean; online?: boolean; code?: string };
export type TestEnvelope = ReturnType<typeof envelope>;

let seq = 0;
export function envelope(from: "mac" | "phone", box = "Ym94", ttl = DAY) {
  return { v: 1, id: crypto.randomUUID(), from, seq: ++seq, expiresAt: Date.now() + ttl, box };
}

export class TestSocket {
  frames: Frame[] = [];
  /** Live pictures, which are the only binary frames. */
  pictures: Uint8Array[] = [];
  closed: Promise<number>;
  closeReason = "";
  private wake: (() => void)[] = [];

  private constructor(readonly ws: WebSocket) {
    ws.binaryType = "arraybuffer";
    ws.onmessage = (e) => {
      if (typeof e.data === "string") this.frames.push(JSON.parse(e.data));
      else this.pictures.push(new Uint8Array(e.data as ArrayBuffer));
      this.wake.splice(0).forEach((f) => f());
    };
    this.closed = new Promise((done) => { ws.onclose = (e) => { this.closeReason = e.reason; done(e.code); }; });
  }

  static async open(base: string, room: string, token: string, path: "ws" | "live" = "ws"): Promise<TestSocket> {
    const ws = new WebSocket(`${base.replace("http", "ws")}/v1/rooms/${room}/${path}`,
      { headers: { Authorization: `Bearer ${token}` } } as unknown as string[]);
    const s = new TestSocket(ws);
    onCleanup(() => ws.close());
    await new Promise<void>((ok, no) => { ws.onopen = () => ok(); ws.onerror = () => no(new Error("refused")); });
    return s;
  }

  /** Removes and returns the next frame of type `t`; frames of other types stay. */
  async next(t: string, timeout = 3000): Promise<Frame> {
    const until = Date.now() + timeout;
    for (;;) {
      const i = this.frames.findIndex((f) => f.t === t);
      if (i >= 0) return this.frames.splice(i, 1)[0]!;
      const left = until - Date.now();
      if (left <= 0) throw new Error(`no "${t}" frame; have ${JSON.stringify(this.frames).slice(0, 300)}`);
      await Promise.race([new Promise<void>((r) => this.wake.push(r)), Bun.sleep(left)]);
    }
  }

  async picture(timeout = 3000): Promise<Uint8Array> {
    const until = Date.now() + timeout;
    while (!this.pictures.length) {
      const left = until - Date.now();
      if (left <= 0) throw new Error("no picture");
      await Promise.race([new Promise<void>((r) => this.wake.push(r)), Bun.sleep(left)]);
    }
    return this.pictures.shift()!;
  }

  async take(t: string, count: number, timeout?: number): Promise<Frame[]> {
    const out: Frame[] = [];
    while (out.length < count) out.push(await this.next(t, timeout));
    return out;
  }

  raw(frame: unknown) { this.ws.send(typeof frame === "string" ? frame : JSON.stringify(frame)); }
  send(env: unknown) { this.raw({ t: "send", env }); }
  ack(cursor: number) { this.raw({ t: "ack", cursor }); }

  /** Sends and waits until the relay has stored it. */
  async deliver(env: TestEnvelope) {
    this.send(env);
    return this.next("sent");
  }

  /** Everything sent before this has been handled once it returns: frames are processed in order. */
  async flush() {
    this.raw({ t: "flush" });
    await this.next("error");
  }

  async close() {
    this.ws.close();
    await this.closed;
  }
}
