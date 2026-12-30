import { afterEach, describe, expect, test } from "bun:test";
import { connect as tcp } from "node:net";
import { DAY, envelope, MINUTE, relay, runCleanups, type TestSocket } from "./helpers";

afterEach(runCleanups);
const ids = (frames: { env?: { id: string } }[]) => frames.map((f) => f.env!.id);

async function connected(options: Parameters<typeof relay>[0] = {}) {
  const r = relay(options);
  const p = await r.pair();
  const mac = await r.connect(p.room, p.macToken), phone = await r.connect(p.room, p.phoneToken);
  return { r, p, mac, phone };
}
const isSilent = async (s: TestSocket, t: string) => {
  await s.flush();
  return !s.frames.some((f) => f.t === t);
};

describe("delivery", () => {
  test("hello comes first, presence follows, both directions work", async () => {
    const r = relay();
    const p = await r.pair();
    const mac = await r.connect(p.room, p.macToken);
    expect(await mac.next("hello")).toEqual({ t: "hello", peer: false });
    const phone = await r.connect(p.room, p.phoneToken);
    expect(await phone.next("hello")).toEqual({ t: "hello", peer: true });
    expect(await mac.next("peer")).toEqual({ t: "peer", online: true });

    const a = envelope("mac"), b = envelope("phone");
    expect(await mac.deliver(a)).toEqual({ t: "sent", id: a.id });
    expect((await phone.next("msg")).env).toEqual(a);
    await phone.deliver(b);
    expect((await mac.next("msg")).env).toEqual(b);

    await phone.close();
    expect(await mac.next("peer")).toEqual({ t: "peer", online: false });
  });

  test("offline envelopes wait, in order, until they are acknowledged", async () => {
    const r = relay();
    const p = await r.pair();
    const mac = await r.connect(p.room, p.macToken);
    const envs = Array.from({ length: 50 }, () => envelope("mac"));
    for (const e of envs) mac.send(e);
    await mac.take("sent", 50);

    let phone = await r.connect(p.room, p.phoneToken);
    await phone.next("hello");
    let got = await phone.take("msg", 50);
    expect(ids(got)).toEqual(envs.map((e) => e.id));
    expect(got.every((f, i) => i === 0 || f.cursor! > got[i - 1]!.cursor!)).toBe(true);
    phone.ack(got[19]!.cursor!);
    await phone.flush();
    await phone.close();

    phone = await r.connect(p.room, p.phoneToken);
    got = await phone.take("msg", 30);
    expect(ids(got)).toEqual(envs.slice(20).map((e) => e.id));
    phone.ack(got[29]!.cursor!);
    await phone.flush();
    await phone.close();
    phone = await r.connect(p.room, p.phoneToken);
    expect(await isSilent(phone, "msg")).toBe(true);
  });

  test("hello is the very first frame even with a full queue, and live messages do not overtake it", async () => {
    const r = relay();
    const p = await r.pair();
    const mac = await r.connect(p.room, p.macToken);
    // 60 MB: far more than a socket buffer holds, so delivery needs several drains.
    const box = "A".repeat(200_000);
    const envs = Array.from({ length: 300 }, () => envelope("mac", box));
    for (const e of envs.slice(0, 280)) { mac.send(e); await mac.next("sent"); }
    const phone = await r.connect(p.room, p.phoneToken);
    for (const e of envs.slice(280)) mac.send(e);
    const got = await phone.take("msg", 300, 15_000);
    expect(ids(got)).toEqual(envs.map((e) => e.id));
    expect(phone.frames[0]!.t).toBe("hello");
  }, 30_000);

  test("a wrong ack cannot delete what was not delivered", async () => {
    const { r, p, mac, phone } = await connected();
    phone.ack(Number.MAX_SAFE_INTEGER);
    await phone.flush();
    const e = envelope("mac");
    await phone.close();
    await mac.deliver(e);
    const again = await r.connect(p.room, p.phoneToken);
    expect((await again.next("msg")).env!.id).toBe(e.id);
    // The Mac's ack does not touch the phone's queue.
    mac.ack(1_000_000);
    await mac.flush();
    await again.close();
    expect((await (await r.connect(p.room, p.phoneToken)).next("msg")).env!.id).toBe(e.id);
  });

  test("a repeated id is confirmed again but stored once, also after delivery, for 7 days", async () => {
    const { r, mac, phone } = await connected();
    const e = envelope("mac");
    await mac.deliver(e);
    phone.ack((await phone.next("msg")).cursor!);
    await phone.flush();
    expect(await mac.deliver(e)).toEqual({ t: "sent", id: e.id });
    expect(await isSilent(phone, "msg")).toBe(true);
    r.clock.offset = 6 * DAY;
    await mac.deliver(e);
    expect(await isSilent(phone, "msg")).toBe(true);
    // The other side's ids are separate.
    await phone.deliver({ ...envelope("phone", "x", 30 * DAY), id: e.id });
    expect((await mac.next("msg")).env!.id).toBe(e.id);
  });

  test("expired envelopes are not delivered; the relay keeps none longer than 7 days", async () => {
    const r = relay();
    const p = await r.pair();
    const mac = await r.connect(p.room, p.macToken);
    const short = envelope("mac", "a", MINUTE), long = envelope("mac", "b", 30 * DAY), past = envelope("mac", "c", -1);
    for (const e of [short, long, past]) expect((await mac.deliver(e)).id).toBe(e.id);
    r.clock.offset = 2 * MINUTE;
    let phone = await r.connect(p.room, p.phoneToken);
    expect((await phone.next("msg")).env!.id).toBe(long.id);
    expect(await isSilent(phone, "msg")).toBe(true);
    await phone.close();
    r.clock.offset = 7 * DAY + 1000;
    phone = await r.connect(p.room, p.phoneToken);
    expect(await isSilent(phone, "msg")).toBe(true);
  });
});

describe("refusals", () => {
  test("wrong role and malformed frames keep the connection", async () => {
    const { mac, phone } = await connected();
    const code = async (frame: unknown) => { mac.raw(frame); return (await mac.next("error")).code; };
    expect(await code({ t: "send", env: envelope("phone") })).toBe("wrong_role");
    const e = envelope("mac");
    for (const bad of ["{", "null", "[]", '"x"', { t: "nope" }, { t: "send" }, { t: "send", env: null }, { t: "send", env: { ...e, id: "a/b" } },
      { t: "send", env: { ...e, seq: "1" } }, { t: "send", env: { ...e, expiresAt: 1.5 } }, { t: "send", env: { ...e, box: 1 } }, { t: "ack" }, { t: "ack", cursor: "1" }]) {
      expect(await code(bad)).toBe("bad_request");
    }
    mac.ws.send(new Uint8Array([1, 2]));
    expect((await mac.next("error")).code).toBe("bad_request");
    expect(await isSilent(phone, "msg")).toBe(true);
    await mac.deliver(e);
    expect((await phone.next("msg")).env).toEqual(e);
  });

  test("256 KB per envelope", async () => {
    const { mac, phone } = await connected();
    const e = envelope("mac", "");
    e.box = "A".repeat(256 * 1024 - JSON.stringify(e).length);
    await mac.deliver(e);
    expect((await phone.next("msg")).env!.box.length).toBe(e.box.length);
    const big = { ...e, id: crypto.randomUUID(), box: e.box + "A" };
    mac.send(big);
    expect(await mac.next("error")).toEqual({ t: "error", code: "too_large", id: big.id });
    mac.send(envelope("mac", "A".repeat(3 * 1024 * 1024)));
    expect((await mac.next("error")).code).toBe("too_large");
  });

  test("2000 queued envelopes per room", async () => {
    const r = relay();
    const p = await r.pair();
    const mac = await r.connect(p.room, p.macToken);
    const envs = Array.from({ length: 2000 }, () => envelope("mac", "x", MINUTE));
    for (const e of envs) mac.send(e);
    await mac.take("sent", 2000, 20_000);
    const extra = envelope("mac");
    mac.send(extra);
    expect(await mac.next("error")).toEqual({ t: "error", code: "queue_full", id: extra.id });
    // Known ids are still confirmed.
    await mac.deliver(envs[5]!);
    // Acknowledging makes room.
    const phone = await r.connect(p.room, p.phoneToken);
    phone.ack((await phone.take("msg", 2000, 20_000))[0]!.cursor!);
    await phone.flush();
    await mac.deliver(extra);
    expect((await phone.next("msg")).env!.id).toBe(extra.id);
    // So does expiry.
    r.clock.offset = 2 * MINUTE;
    await mac.deliver(envelope("mac"));
  }, 60_000);
});

describe("one socket per role", () => {
  test("a newer socket replaces the older and gets what was not acknowledged", async () => {
    const { r, p, mac, phone } = await connected();
    const e = envelope("mac");
    await mac.deliver(e);
    const old = await phone.next("msg");
    await mac.next("peer");
    const newer = await r.connect(p.room, p.phoneToken);
    expect(await phone.closed).toBe(4000);
    expect(await newer.next("hello")).toEqual({ t: "hello", peer: true });
    expect(await newer.next("msg")).toEqual(old);
    // The Mac never sees the phone go offline.
    expect(await isSilent(mac, "peer")).toBe(true);
    await mac.deliver(envelope("mac"));
    await newer.next("msg");
  });

  test("claiming again closes the old phone, drops the queue both ways, and the Mac stays", async () => {
    const { r, p, mac, phone } = await connected();
    await mac.next("peer");
    await mac.deliver(envelope("mac"));
    await phone.deliver(envelope("phone"));
    const { code } = (await (await r.call("POST", `/v1/rooms/${p.room}/code`, p.macToken)).json()) as { code: string };
    const { phoneToken } = (await (await r.claim(p.room, code)).json()) as { phoneToken: string };
    expect(await phone.closed).toBe(4001);
    expect(await mac.next("peer")).toEqual({ t: "peer", online: false });
    await expect(r.connect(p.room, p.phoneToken)).rejects.toThrow();
    const next = await r.connect(p.room, phoneToken);
    await next.next("hello");
    expect(await isSilent(next, "msg")).toBe(true);
    const mac2 = await r.connect(p.room, p.macToken);
    expect(await isSilent(mac2, "msg")).toBe(true);
    const e = envelope("mac");
    await mac2.deliver(e);
    expect((await next.next("msg")).env!.id).toBe(e.id);
  });

  test("a socket that stops answering is closed", async () => {
    const r = relay({ socketIdleSeconds: 8 });
    const p = await r.pair();
    const mac = await r.connect(p.room, p.macToken);
    // A raw connection that upgrades and then ignores pings, like a phone that lost its network.
    const s = tcp(r.port, "127.0.0.1", () =>
      s.write(`GET /v1/rooms/${p.room}/ws HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${btoa("0123456789abcdef")}\r\nAuthorization: Bearer ${p.phoneToken}\r\n\r\n`));
    s.on("error", () => {});
    s.once("data", () => s.pause());
    expect((await mac.next("peer")).online).toBe(true);
    expect((await mac.next("peer", 25_000)).online).toBe(false);
    s.destroy();
    // The Mac answers pings and is still there.
    await mac.flush();
  }, 30_000);
});
