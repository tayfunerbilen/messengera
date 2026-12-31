import { afterEach, expect, test } from "bun:test";
import { connect as tcp } from "node:net";
import { envelope, relay, runCleanups, type TestSocket } from "./helpers";

afterEach(runCleanups);

/** A frame as the relay sees it: the flags, a number, and something sealed. */
function frame(isKey: boolean, number: number, size = 100): Uint8Array<ArrayBuffer> {
  const f = new Uint8Array(size).fill(7);
  f[0] = isKey ? 1 : 0;
  new DataView(f.buffer).setUint32(1, number);
  return f;
}
const numberOf = (f: Uint8Array) => new DataView(f.buffer, f.byteOffset).getUint32(1);
const peer = async (s: TestSocket) => (await s.next("live")).peer;

async function live(options: Parameters<typeof relay>[0] = {}) {
  const r = relay(options);
  const p = await r.pair();
  const mac = await r.connect(p.room, p.macToken, "live"), phone = await r.connect(p.room, p.phoneToken, "live");
  expect([await peer(mac), await peer(mac), await peer(phone)]).toEqual([false, true, true]);
  return { r, p, mac, phone };
}

test("frames go both ways as they are, and each side learns when the other comes and goes", async () => {
  const { r, p, mac, phone } = await live();
  const largest = frame(true, 1, 512 * 1024), seen = frame(false, 1, 38);
  mac.ws.send(largest);
  expect(await phone.picture()).toEqual(largest);
  phone.ws.send(seen);
  expect(await mac.picture()).toEqual(seen);

  await phone.close();
  expect(await peer(mac)).toBe(false);
  // Nothing waits for a phone that is not there.
  mac.ws.send(frame(true, 2));
  await Bun.sleep(50);
  const again = await r.connect(p.room, p.phoneToken, "live");
  expect([await peer(again), await peer(mac)]).toEqual([true, true]);

  const newer = await r.connect(p.room, p.phoneToken, "live");
  expect(await again.closed).toBe(4000);
  // The Mac hears of the new one, and only of that.
  expect([await peer(newer), await peer(mac)]).toEqual([true, true]);
  // Text, nothing and too much are ignored without a word.
  for (const f of ["{}", new Uint8Array(0), frame(true, 3, 512 * 1024 + 1), frame(true, 4)]) mac.ws.send(f);
  expect(numberOf(await newer.picture())).toBe(4);
  expect(newer.pictures).toEqual([]);
  expect([...mac.frames, ...newer.frames]).toEqual([]);
});

test("a live socket is no presence, and the main one does not notice it", async () => {
  const { r, p, phone } = await live();
  const mac = await r.connect(p.room, p.macToken);
  expect(await mac.next("hello")).toEqual({ t: "hello", peer: false });
  const main = await r.connect(p.room, p.phoneToken);
  expect(await main.next("hello")).toEqual({ t: "hello", peer: true });
  await mac.next("peer");
  await phone.close();
  const e = envelope("mac");
  await mac.deliver(e);
  expect((await main.next("msg")).env).toEqual(e);
  await mac.flush();
  expect(mac.frames).toEqual([]);
});

test("a phone that cannot keep up gets no picture whose predecessor is missing, and confirmations still pass", async () => {
  const r = relay({ limits: { liveBytesPerSecond: 1e9 } });
  const p = await r.pair();
  const mac = await r.connect(p.room, p.macToken, "live");
  // A raw connection, because it can stop reading.
  const got: { isKey: boolean; number: number }[] = [];
  let bytes = Buffer.alloc(0);
  const s = tcp(r.port, "127.0.0.1", () =>
    s.write(`GET /v1/rooms/${p.room}/live HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${btoa("0123456789abcdef")}\r\nAuthorization: Bearer ${p.phoneToken}\r\n\r\n`));
  s.on("data", (d: Buffer) => {
    bytes = Buffer.concat([bytes, d]);
    const head = bytes.indexOf("\r\n\r\n");
    if (bytes[0] === 0x48 && head >= 0) bytes = bytes.subarray(head + 4);
    // The first byte is the kind, the second the size; only a picture here is so large that 8 more bytes hold it.
    while (bytes.length > 10) {
      const isLarge = bytes[1] === 127, from = isLarge ? 10 : 2, end = from + (isLarge ? Number(bytes.readBigUInt64BE(2)) : bytes[1]!);
      if (bytes.length < end) return;
      if (isLarge) got.push({ isKey: bytes[from] === 1, number: numberOf(bytes.subarray(from, end)) });
      bytes = bytes.subarray(end);
    }
  });
  expect([await peer(mac), await peer(mac)]).toEqual([false, true]);
  s.pause();

  for (let n = 1; n <= 200; n++) mac.ws.send(frame(n === 1, n, 100_000));
  await Bun.sleep(300);
  // A masked binary frame with an empty mask.
  s.write(Buffer.concat([Buffer.from([0x82, 0x80 | 38, 0, 0, 0, 0]), frame(false, 9, 38)]));
  expect(numberOf(await mac.picture())).toBe(9);

  s.resume();
  // Told again that the phone is here, the Mac begins anew.
  expect(await peer(mac)).toBe(true);
  mac.ws.send(frame(false, 201, 100_000));
  mac.ws.send(frame(true, 202, 100_000));
  mac.ws.send(frame(false, 203, 100_000));
  while (got.at(-1)?.number !== 203) await Bun.sleep(10);
  const before = got.length - 2;
  expect(before).toBeLessThan(200);
  expect(got.map((f) => f.number)).toEqual([...Array.from({ length: before }, (_, i) => i + 1), 202, 203]);
  expect(got.at(-2)!.isKey).toBe(true);
  s.destroy();
  while (!r.logs.some((l) => l.includes(`left out=${201 - before}`))) await Bun.sleep(10);
}, 15_000);

test("a sender that floods the relay is cut down until the next second", async () => {
  const { r, mac, phone } = await live({ limits: { liveBytesPerSecond: 1000 } });
  for (const f of [frame(true, 1, 600), frame(false, 2, 600), frame(true, 3, 600)]) mac.ws.send(f);
  expect(numberOf(await phone.picture())).toBe(1);
  await Bun.sleep(50);
  r.clock.offset = 1000;
  mac.ws.send(frame(false, 4));
  mac.ws.send(frame(true, 5));
  expect(numberOf(await phone.picture())).toBe(5);
});

test("needs a token, and closes with a new claim, with the room and with the relay", async () => {
  const { r, p, mac, phone } = await live();
  for (const token of ["wrong", undefined]) expect((await r.call("GET", `/v1/rooms/${p.room}/live`, token)).status).toBe(401);
  const { code } = (await (await r.call("POST", `/v1/rooms/${p.room}/code`, p.macToken)).json()) as { code: string };
  const { phoneToken } = (await (await r.claim(p.room, code)).json()) as { phoneToken: string };
  expect(await phone.closed).toBe(4001);
  expect(await peer(mac)).toBe(false);
  await expect(r.connect(p.room, p.phoneToken, "live")).rejects.toThrow();
  const next = await r.connect(p.room, phoneToken, "live");
  expect((await r.call("DELETE", `/v1/rooms/${p.room}`, p.macToken)).status).toBe(204);
  expect(await Promise.all([mac.closed, next.closed])).toEqual([4001, 4001]);

  const other = await r.pair();
  const last = await r.connect(other.room, other.macToken, "live");
  await r.stop();
  await last.closed;
  expect(last.closeReason).toBe("restarting");
});
