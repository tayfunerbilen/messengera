/** A clock that only moves when a test says so. */
export class Clock {
  time = new Date(2026, 11, 30, 12, 0).getTime()
  private waiting: { at: number; run: () => void }[] = []

  now = () => this.time

  after = (ms: number, run: () => void) => {
    const timer = { at: this.time + ms, run }
    this.waiting.push(timer)
    return { cancel: () => void (this.waiting = this.waiting.filter(t => t !== timer)) }
  }

  async pass(ms: number) {
    const end = this.time + ms
    await settled()
    for (;;) {
      const next = this.waiting.filter(t => t.at <= end).sort((a, b) => a.at - b.at)[0]
      if (!next) break
      this.waiting = this.waiting.filter(t => t !== next)
      this.time = Math.max(this.time, next.at)
      next.run()
      await settled()
    }
    this.time = end
  }
}

/** Everything that needs no time is done. */
export async function settled() {
  for (let i = 0; i < 40; i++) await Promise.resolve()
}
