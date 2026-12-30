import { afterEach, expect, test } from "bun:test";
import { connect as tcp } from "node:net";
import { join } from "node:path";
import { api, envelope, onCleanup, runCleanups, SECRET, tempDir } from "./helpers";

afterEach(runCleanups);
const main = join(import.meta.dir, "../src/main.ts");

function spawn(env: Record<string, string>) {
  const p = Bun.spawn(["bun", main], { env: { PATH: process.env.PATH!, ...env }, stdout: "pipe", stderr: "pipe" });
  onCleanup(async () => { p.kill("SIGKILL"); await p.exited; });
  return p;
}

async function start(dataDir: string) {
  const p = spawn({ ERA_RELAY_SECRET: SECRET, PORT: "0", ERA_DATA_DIR: dataDir });
  let output = "";
  const ready = Promise.withResolvers<string>();
  const ended = (async () => {
    for await (const chunk of p.stdout as unknown as AsyncIterable<Uint8Array>) {
      output += new TextDecoder().decode(chunk);
      const port = /listening port=(\d+)/.exec(output)?.[1];
      if (port) ready.resolve(port);
    }
    ready.reject(new Error("did not start"));
  })();
  const port = await ready.promise;
  return { ...api(`http://127.0.0.1:${port}`), kill: async (s: NodeJS.Signals) => { p.kill(s); const code = await p.exited; await ended; return code; }, output: () => output };
}

test("everything survives kill -9: tokens, codes, queue, order, known ids, blobs", async () => {
  const dir = tempDir();
  let r = await start(dir);
  const p = await r.pair(), open = await r.createRoom();
  const blob = `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`;
  await r.call("PUT", blob, p.macToken, "cipher");
  let mac = await r.connect(p.room, p.macToken), phone = await r.connect(p.room, p.phoneToken);
  const envs = Array.from({ length: 5 }, () => envelope("mac"));
  for (const e of envs) await mac.deliver(e);
  const first = await phone.take("msg", 5);
  phone.ack(first[1]!.cursor!);
  await phone.flush();
  await r.kill("SIGKILL");
  await mac.closed;

  r = await start(dir);
  mac = await r.connect(p.room, p.macToken);
  // The Mac did not see `sent` for some reason and repeats; then it goes on.
  await mac.deliver(envs[0]!);
  await mac.deliver(envs[4]!);
  const later = envelope("mac");
  await mac.deliver(later);
  phone = await r.connect(p.room, p.phoneToken);
  const got = await phone.take("msg", 4);
  expect(got.slice(0, 3)).toEqual(first.slice(2));
  expect(got[3]!.env!.id).toBe(later.id);
  expect(got[3]!.cursor!).toBeGreaterThan(first[4]!.cursor!);
  await phone.flush();
  expect(phone.frames.some((f) => f.t === "msg")).toBe(false);
  expect(await (await r.call("GET", blob, p.phoneToken)).text()).toBe("cipher");
  expect((await r.claim(open.room, open.code)).status).toBe(200);
});

test("SIGTERM closes sockets politely, exits 0, and logs hold no secrets", async () => {
  const dir = tempDir();
  const r = await start(dir);
  const p = await r.pair();
  const mac = await r.connect(p.room, p.macToken), phone = await r.connect(p.room, p.phoneToken);
  const e = envelope("mac", "c2VjcmV0LWNvbnRlbnQ=");
  await mac.deliver(e);
  await phone.next("msg");
  await r.call("POST", "/v1/rooms", "wrong-secret-value");
  const code = r.kill("SIGTERM");
  // By reason: Bun's client reports code 1001 as 1000.
  await Promise.all([mac.closed, phone.closed]);
  expect([mac.closeReason, phone.closeReason]).toEqual(["restarting", "restarting"]);
  expect(await code).toBe(0);
  const log = r.output();
  expect(log).toContain("stopped");
  for (const s of [SECRET, "wrong-secret-value", p.macToken, p.phoneToken, p.code, p.room, e.box, e.id]) expect(log).not.toContain(s);
});

test("an upload that is running at SIGTERM still completes", async () => {
  const dir = tempDir();
  const r = await start(dir);
  const p = await r.pair();
  const path = `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`;
  const answer = Promise.withResolvers<string>();
  const s = tcp(Number(new URL(r.base).port), "127.0.0.1", () =>
    s.write(`PUT ${path} HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\nAuthorization: Bearer ${p.macToken}\r\n\r\nabc`));
  s.on("data", (d) => answer.resolve(d.toString()));
  s.on("error", answer.reject);
  await Bun.sleep(200);
  const code = r.kill("SIGTERM");
  await Bun.sleep(300);
  s.write("def");
  expect(await answer.promise).toStartWith("HTTP/1.1 204");
  s.destroy();
  expect(await code).toBe(0);
  const again = await start(dir);
  expect(await (await again.call("GET", path, p.phoneToken)).text()).toBe("abcdef");
});

test("a second process on the same data refuses to start", async () => {
  const dir = tempDir();
  await start(dir);
  const second = spawn({ ERA_RELAY_SECRET: SECRET, PORT: "0", ERA_DATA_DIR: dir });
  expect(await second.exited).toBe(1);
  expect(await new Response(second.stderr).text()).toContain("in use by another relay process");
}, 15_000);

test("a port that is taken stops the start", async () => {
  const r = await start(tempDir());
  const second = spawn({ ERA_RELAY_SECRET: SECRET, PORT: new URL(r.base).port, ERA_DATA_DIR: tempDir() });
  expect(await second.exited).toBe(1);
  expect(await new Response(second.stderr).text()).toContain("already in use");
});

test("a missing or short secret and a bad port stop the start", async () => {
  for (const env of [{}, { ERA_RELAY_SECRET: "x".repeat(23) }, { ERA_RELAY_SECRET: SECRET, PORT: "abc" }]) {
    const p = spawn({ ERA_DATA_DIR: tempDir(), ...env } as Record<string, string>);
    expect(await p.exited).toBe(1);
    expect(await new Response(p.stderr).text()).toMatch(/ERA_RELAY_SECRET|PORT/);
  }
});
