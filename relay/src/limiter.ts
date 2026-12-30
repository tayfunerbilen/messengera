/** Counts events per key in fixed windows. */
export class Limiter {
  private entries = new Map<string, { count: number; resetAt: number }>();

  constructor(private max: number, private windowMs: number, private now: () => number) {}

  /** Records one event. False once the key is over its limit. */
  hit(key: string): boolean {
    const now = this.now();
    let e = this.entries.get(key);
    if (!e || e.resetAt <= now) {
      // Many addresses at once must not grow memory without bound.
      if (this.entries.size >= 50_000) this.purge();
      if (this.entries.size >= 50_000) this.entries.clear();
      e = { count: 0, resetAt: now + this.windowMs };
      this.entries.set(key, e);
    }
    return ++e.count <= this.max;
  }

  isBlocked(key: string): boolean {
    const e = this.entries.get(key);
    return !!e && e.resetAt > this.now() && e.count >= this.max;
  }

  purge() {
    const now = this.now();
    for (const [key, e] of this.entries) if (e.resetAt <= now) this.entries.delete(key);
  }
}

/** One subscriber usually owns a whole IPv6 /64, so those addresses share a key. */
export function limiterKey(address: string): string {
  const ip = address.trim().toLowerCase().replace(/^::ffff:(?=\d+\.)/, "");
  if (!ip.includes(":")) return ip;
  const [head = "", tail] = ip.split("%")[0]!.split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":") + "::/64";
}
