import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, readdirSync, writeFileSync } from "node:fs";
import { connect as tcp } from "node:net";
import { join } from "node:path";
import { limiterKey } from "../src/limiter";
import { DAY, errorOf, MINUTE, relay, runCleanups } from "./helpers";

afterEach(runCleanups);
const MB = 1024 * 1024;

describe("rooms and pairing", () => {
  test("health, unknown paths and methods", async () => {
    const r = relay();
    const h = await r.call("GET", "/healthz");
    expect([h.status, await h.json()]).toEqual([200, { ok: true }]);
    for (const [m, p] of [["GET", "/"], ["GET", "/v1/rooms"], ["POST", "/healthz"], ["GET", "/v1/rooms/x/claim"]] as const) {
      expect(await errorOf(await r.call(m, p))).toEqual([404, "not_found"]);
    }
  });

  test("a room needs the relay secret", async () => {
    const r = relay();
    expect(await errorOf(await r.call("POST", "/v1/rooms"))).toEqual([401, "unauthorized"]);
    expect(await errorOf(await r.call("POST", "/v1/rooms", "wrong"))).toEqual([401, "unauthorized"]);
    const room = await r.createRoom();
    expect(Object.keys(room).sort()).toEqual(["code", "macToken", "room"]);
    expect(room.macToken).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(room.code).toMatch(/^[A-Za-z0-9_-]{43}$/);
  });

  test("a code works once", async () => {
    const r = relay();
    const { room, code } = await r.createRoom();
    const answers = await Promise.all(Array.from({ length: 5 }, () => r.claim(room, code)));
    expect(answers.map((a) => a.status).sort()).toEqual([200, 404, 404, 404, 404]);
  });

  test("wrong code, wrong room, bad body", async () => {
    const r = relay();
    const { room, code } = await r.createRoom();
    expect(await errorOf(await r.claim(room, "nope"))).toEqual([404, "not_found"]);
    expect(await errorOf(await r.claim(crypto.randomUUID(), code))).toEqual([404, "not_found"]);
    expect(await errorOf(await r.claim("..%2f..", code))).toEqual([404, "not_found"]);
    expect(await errorOf(await r.claim(room, 5))).toEqual([400, "bad_request"]);
    expect(await errorOf(await r.call("POST", `/v1/rooms/${room}/claim`, null, "null"))).toEqual([400, "bad_request"]);
    expect(await errorOf(await r.call("POST", `/v1/rooms/${room}/claim`, null, "{"))).toEqual([400, "bad_request"]);
    expect(await errorOf(await r.claim(room, "x".repeat(5000)))).toEqual([413, "too_large"]);
    expect((await r.claim(room, code)).status).toBe(200);
  });

  test("a code expires after 10 minutes", async () => {
    const r = relay();
    const a = await r.createRoom(), b = await r.createRoom();
    r.clock.offset = 10 * MINUTE - 2000;
    expect((await r.claim(a.room, a.code)).status).toBe(200);
    r.clock.offset = 10 * MINUTE;
    expect(await errorOf(await r.claim(b.room, b.code))).toEqual([404, "not_found"]);
  });

  test("a new code replaces the earlier one and only the Mac may ask", async () => {
    const r = relay();
    const p = await r.pair();
    const path = `/v1/rooms/${p.room}/code`;
    expect(await errorOf(await r.call("POST", path, p.phoneToken))).toEqual([401, "unauthorized"]);
    const first = (await (await r.call("POST", path, p.macToken)).json()) as { code: string };
    const second = (await (await r.call("POST", path, p.macToken)).json()) as { code: string };
    expect((await r.claim(p.room, first.code)).status).toBe(404);
    expect((await r.claim(p.room, second.code)).status).toBe(200);
    // The old phone token died with the claim.
    expect((await r.call("GET", `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`, p.phoneToken)).status).toBe(401);
  });

  test("only the Mac deletes a room, with everything in it", async () => {
    const r = relay();
    const p = await r.pair(), other = await r.pair();
    const path = `/v1/rooms/${p.room}`, blob = `${path}/blobs/${crypto.randomUUID()}`;
    expect((await r.call("PUT", blob, p.macToken, "x")).status).toBe(204);
    const phone = await r.connect(p.room, p.phoneToken);
    expect(await errorOf(await r.call("DELETE", path, p.phoneToken))).toEqual([401, "unauthorized"]);
    expect(await errorOf(await r.call("DELETE", path, other.macToken))).toEqual([401, "unauthorized"]);
    expect((await r.call("DELETE", path, p.macToken)).status).toBe(204);
    expect(await phone.closed).toBe(4001);
    expect(existsSync(join(r.dataDir, "blobs", p.room))).toBe(false);
    for (const token of [p.macToken, p.phoneToken]) expect((await r.call("GET", blob, token)).status).toBe(401);
    expect((await r.call("GET", `/v1/rooms/${other.room}/blobs/${crypto.randomUUID()}`, other.macToken)).status).toBe(404);
  });

  test("a token opens only its own room", async () => {
    const r = relay();
    const a = await r.pair(), b = await r.pair();
    expect((await r.call("POST", `/v1/rooms/${b.room}/code`, a.macToken)).status).toBe(401);
    expect((await r.call("GET", `/v1/rooms/${b.room}/ws`, a.phoneToken)).status).toBe(401);
    expect((await r.call("GET", `/v1/rooms/${crypto.randomUUID()}/ws`, a.phoneToken)).status).toBe(401);
    expect((await r.call("GET", `/v1/rooms/${a.room}/ws`)).status).toBe(401);
    // Never accepted in the URL.
    expect((await r.call("GET", `/v1/rooms/${a.room}/ws?token=${a.macToken}`)).status).toBe(401);
    expect(await errorOf(await r.call("GET", `/v1/rooms/${a.room}/ws`, a.macToken))).toEqual([400, "bad_request"]);
  });
});

describe("limits per address", () => {
  test("claims", async () => {
    const r = relay();
    const { room, code } = await r.createRoom();
    for (let i = 0; i < 10; i++) expect((await r.claim(room, "wrong")).status).toBe(404);
    expect(await errorOf(await r.claim(room, code))).toEqual([429, "rate_limited"]);
    r.clock.offset = MINUTE;
    expect((await r.claim(room, code)).status).toBe(200);
  });

  test("a wrong relay secret blocks even the right one for a while", async () => {
    const r = relay();
    for (let i = 0; i < 10; i++) expect((await r.call("POST", "/v1/rooms", "wrong")).status).toBe(401);
    expect(await errorOf(await r.call("POST", "/v1/rooms", "wrong"))).toEqual([429, "rate_limited"]);
    r.clock.offset = MINUTE;
    expect((await r.createRoom()).room).toBeString();
  });

  test("wrong tokens end in 429 but a valid token still passes", async () => {
    const r = relay({ limits: { failedAuthPerMinute: 3 } });
    const p = await r.pair();
    const path = `/v1/rooms/${p.room}/code`;
    const got = [];
    for (let i = 0; i < 5; i++) got.push((await r.call("POST", path, "wrong")).status);
    expect(got).toEqual([401, 401, 401, 429, 429]);
    expect((await r.call("POST", path, p.macToken)).status).toBe(200);
  });

  test("X-Forwarded-For counts only when the proxy is trusted, and then only its last entry", async () => {
    const plain = relay({ limits: { claimsPerMinute: 2 } });
    const a = await plain.createRoom();
    const got = [];
    for (let i = 0; i < 3; i++) got.push((await plain.claim(a.room, "x", { "X-Forwarded-For": `10.0.0.${i}` })).status);
    expect(got).toEqual([404, 404, 429]);
    expect(plain.logs.filter((l) => l.includes("ERA_TRUST_PROXY")).length).toBe(1);

    const trusted = relay({ limits: { claimsPerMinute: 2 }, trustProxy: true });
    const b = await trusted.createRoom();
    const claim = async (xff: string) => (await trusted.claim(b.room, "x", { "X-Forwarded-For": xff })).status;
    expect([await claim("1.1.1.1, 9.9.9.9"), await claim("2.2.2.2, 9.9.9.9"), await claim("3.3.3.3, 9.9.9.9")]).toEqual([404, 404, 429]);
    expect(await claim("9.9.9.9, 8.8.8.8")).toBe(404);
  });

  test("address keys", () => {
    expect(limiterKey("::ffff:10.0.0.1")).toBe("10.0.0.1");
    expect(limiterKey("2001:db8:1:2:3:4:5:6")).toBe("2001:db8:1:2::/64");
    expect(limiterKey("2001:0DB8:0001:0002::9")).toBe("2001:db8:1:2::/64");
    expect(limiterKey("2001:db8::9")).toBe("2001:db8:0:0::/64");
    expect(limiterKey("::1")).toBe("0:0:0:0::/64");
  });
});

describe("blobs", () => {
  const data = (n: number) => crypto.getRandomValues(new Uint8Array(65536)).slice(0, Math.min(n, 65536));
  const big = (n: number) => { const b = new Uint8Array(n); for (let i = 0; i < n; i += 65536) b.set(data(n - i), i); return b; };

  test("both sides store, read and delete", async () => {
    const r = relay();
    const p = await r.pair();
    const id = crypto.randomUUID(), path = `/v1/rooms/${p.room}/blobs/${id}`, bytes = big(5 * MB + 17);
    const put = await r.call("PUT", path, p.macToken, bytes);
    expect([put.status, await put.text()]).toEqual([204, ""]);
    expect(await errorOf(await r.call("PUT", path, p.phoneToken, "x"))).toEqual([409, "exists"]);
    const got = await r.call("GET", path, p.phoneToken);
    expect(got.status).toBe(200);
    expect(Buffer.compare(Buffer.from(await got.arrayBuffer()), Buffer.from(bytes))).toBe(0);
    expect((await r.call("DELETE", path, p.phoneToken)).status).toBe(204);
    expect(await errorOf(await r.call("GET", path, p.macToken))).toEqual([404, "not_found"]);
    expect((await r.call("DELETE", path, p.phoneToken)).status).toBe(204);
    expect(readdirSync(join(r.dataDir, "blobs", p.room))).toEqual([]);
  });

  test("auth, other rooms and ids that are not UUIDs", async () => {
    const r = relay();
    const p = await r.pair(), other = await r.pair();
    const id = crypto.randomUUID();
    expect((await r.call("PUT", `/v1/rooms/${p.room}/blobs/${id}`, null, "x")).status).toBe(401);
    expect((await r.call("PUT", `/v1/rooms/${p.room}/blobs/${id}`, other.macToken, "x")).status).toBe(401);
    for (const bad of [id.toUpperCase(), "x", `${id}x`, `${id}%00`, `${id}%0a`, "%2e%2e%2f%2e%2e%2frelay.sqlite", "..%2F..%2Frelay.sqlite", "..%5crelay.sqlite"]) {
      expect(await errorOf(await r.call("PUT", `/v1/rooms/${p.room}/blobs/${bad}`, p.macToken, "x"))).toEqual([400, "bad_request"]);
      expect(await errorOf(await r.call("GET", `/v1/rooms/${p.room}/blobs/${bad}`, p.macToken))).toEqual([400, "bad_request"]);
    }
    // fetch would normalise "..", so send it by hand.
    const raw = await new Promise<string>((done) => {
      const s = tcp(r.port, "127.0.0.1", () =>
        s.write(`GET /v1/rooms/${p.room}/blobs/../../../relay.sqlite HTTP/1.1\r\nHost: x\r\nConnection: close\r\nAuthorization: Bearer ${p.macToken}\r\n\r\n`));
      s.once("data", (d) => { done(d.toString()); s.destroy(); });
    });
    expect(raw).toStartWith("HTTP/1.1 404");
    expect(readdirSync(r.dataDir).filter((f) => !f.startsWith("relay.sqlite"))).toEqual(["blobs"]);
  });

  test("15 MB fits, one byte more does not", async () => {
    const r = relay();
    const p = await r.pair();
    const put = (body: BodyInit) => r.call("PUT", `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`, p.macToken, body);
    expect((await put(big(15 * MB))).status).toBe(204);
    expect(await errorOf(await put(big(15 * MB + 1)))).toEqual([413, "too_large"]);
    expect(readdirSync(join(r.dataDir, "blobs", p.room)).length).toBe(1);
  });

  test("bodies without a length are refused and cannot block the relay", async () => {
    const r = relay();
    const p = await r.pair();
    const chunk = Buffer.concat([Buffer.from("100000\r\n"), Buffer.alloc(MB), Buffer.from("\r\n")]);
    for (let i = 0; i < 4; i++) {
      for (const [method, path] of [["PUT", `blobs/${crypto.randomUUID()}`], ["POST", "claim"]]) {
        const answer = await new Promise<string>((done) => {
          let text = "";
          const s = tcp(r.port, "127.0.0.1", () => {
            s.write(`${method} /v1/rooms/${p.room}/${path} HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nAuthorization: Bearer ${p.macToken}\r\n\r\n`);
            for (let n = 0; n < 40; n++) s.write(chunk);
          });
          s.on("data", (d) => { text += d; s.destroy(); });
          s.on("error", () => {});
          s.on("close", () => done(text));
        });
        expect(answer).toStartWith("HTTP/1.1 400");
        expect((await r.call("GET", "/healthz")).status).toBe(200);
      }
    }
  });

  test("a full room gives up its oldest blobs, also for parallel uploads", async () => {
    const r = relay({ limits: { roomBlobBytes: 3 * MB } });
    const p = await r.pair();
    const put = (id: string, n: number) => r.call("PUT", `/v1/rooms/${p.room}/blobs/${id}`, p.macToken, new Uint8Array(n));
    const files = () => readdirSync(join(r.dataDir, "blobs", p.room)).sort();
    const got = await Promise.all(Array.from({ length: 6 }, () => put(crypto.randomUUID(), MB)));
    expect(got.map((g) => g.status)).toEqual(Array(6).fill(204));
    expect(files().length).toBe(3);
    // Another room has its own quota.
    const q = await r.pair();
    expect((await r.call("PUT", `/v1/rooms/${q.room}/blobs/${crypto.randomUUID()}`, q.macToken, new Uint8Array(MB))).status).toBe(204);
    expect(files().length).toBe(3);
    // The newest ones stay, and no more go than needed.
    const ids = Array.from({ length: 4 }, () => crypto.randomUUID());
    for (const id of ids) {
      r.clock.offset += 1000;
      expect((await put(id, MB)).status).toBe(204);
    }
    expect(files()).toEqual(ids.slice(1).sort());
    r.clock.offset += 1000;
    const small = crypto.randomUUID();
    await put(small, 1);
    expect(files()).toEqual([ids[2]!, ids[3]!, small].sort());
    expect(await errorOf(await put(crypto.randomUUID(), 3 * MB + 1))).toEqual([507, "storage_full"]);
  });

  test("two uploads of one id: one wins", async () => {
    const r = relay();
    const p = await r.pair();
    const path = `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`;
    const got = await Promise.all([1, 2, 3].map(() => r.call("PUT", path, p.macToken, big(2 * MB))));
    expect(got.map((g) => g.status).sort()).toEqual([204, 409, 409]);
  });

  test("an aborted upload leaves nothing behind", async () => {
    const r = relay();
    const p = await r.pair();
    const path = `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`;
    await new Promise<void>((done) => {
      const s = tcp(r.port, "127.0.0.1", () => {
        s.write(`PUT ${path} HTTP/1.1\r\nHost: x\r\nContent-Length: 1000000\r\nAuthorization: Bearer ${p.macToken}\r\n\r\n`);
        s.write(Buffer.alloc(200_000));
        setTimeout(() => { s.destroy(); done(); }, 100);
      });
    });
    const dir = join(r.dataDir, "blobs", p.room);
    for (let i = 0; i < 40 && existsSync(dir) && readdirSync(dir).length; i++) await Bun.sleep(50);
    expect(existsSync(dir) ? readdirSync(dir) : []).toEqual([]);
    expect((await r.call("GET", path, p.macToken)).status).toBe(404);
    expect((await r.call("PUT", path, p.macToken, "again")).status).toBe(204);
  });

  test("blobs expire after 7 days and the timer removes the file", async () => {
    const r = relay({ cleanupIntervalMs: 50 });
    const p = await r.pair();
    const path = `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`;
    await r.call("PUT", path, p.macToken, "x");
    r.clock.offset = 7 * DAY - MINUTE;
    await Bun.sleep(120);
    expect((await r.call("GET", path, p.phoneToken)).status).toBe(200);
    r.clock.offset = 7 * DAY + 1000;
    expect((await r.call("GET", path, p.phoneToken)).status).toBe(404);
    await Bun.sleep(120);
    expect(readdirSync(join(r.dataDir, "blobs", p.room))).toEqual([]);
  });

  test("files without a record are removed at start", async () => {
    const a = relay();
    const p = await a.pair();
    const path = `/v1/rooms/${p.room}/blobs/${crypto.randomUUID()}`;
    await a.call("PUT", path, p.macToken, "keep");
    await a.stop();
    const stray = join(a.dataDir, "blobs", p.room, `${crypto.randomUUID()}.part`);
    writeFileSync(stray, "half");
    const b = relay({ dataDir: a.dataDir });
    expect(existsSync(stray)).toBe(false);
    expect(await (await b.call("GET", path, p.phoneToken)).text()).toBe("keep");
  });
});
