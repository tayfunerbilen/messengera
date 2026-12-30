import type { Activity } from './activity'

export type After = (ms: number, run: () => void) => { cancel: () => void }

/** No more than one report in this time. A line that stands shorter is not worth showing. */
const PAUSE_MS = 1_500
/** Steps that all are over in a moment must not freeze the line for good. */
const LONGEST_FREEZE_MS = 6_000
/** Between two turns that follow each other there is no rest worth telling. */
const GAP_MS = 300
/** The service forgets what is not renewed. */
const RENEW_MS = 60_000
const BACK_OFF_MS = [1_000, 2_000, 5_000, 10_000, 20_000]

/**
 * Tells the service what the session does, one report at a time, and only the newest state.
 * It does not rest before the service has confirmed the last one: a lost "finished" would leave the phone with a state that is over.
 */
export class Reporter {
  private after: After | undefined
  private timer: { cancel: () => void } | undefined
  private isSending = false
  private failures = 0
  private lastAt = 0
  private sent: Activity | undefined
  private confirmed: string | undefined
  private seen = ''
  private seenAt = 0
  private changedAt: number | undefined
  /** Counts the times everything began anew. */
  private round = 0

  /** `send` tells whether the service took the report. */
  constructor(
    private readonly read: () => Activity,
    private readonly send: (activity: Activity) => Promise<boolean>,
    private readonly clock: () => number = Date.now,
  ) {}

  start(after: After) {
    this.after = after
    this.again()
  }

  stop() {
    this.after = undefined
    this.timer?.cancel()
  }

  /** The service may know nothing any more. */
  again() {
    this.round += 1
    this.confirmed = this.sent = undefined
    this.failures = 0
    this.look()
  }

  look() {
    if (!this.after || this.isSending) return
    const activity = this.read()
    const key = JSON.stringify(activity)
    const now = this.clock()
    if (key === this.confirmed) {
      this.changedAt = undefined
      this.seen = key
      if (activity.phase === 'idle') return this.wake(undefined)
      const rest = this.lastAt + RENEW_MS - now
      if (rest > 0) return this.wake(activity.until === undefined ? rest : Math.min(rest, activity.until - now + 1))
      return void this.report(activity, key)
    }
    if (key !== this.seen) this.seenAt = now
    this.seen = key
    this.changedAt ??= now
    let due = this.lastAt + (this.failures > 0 ? BACK_OFF_MS[Math.min(this.failures, BACK_OFF_MS.length) - 1]! : PAUSE_MS)
    // In a list nothing flashes up: every step stays there.
    if (this.failures === 0 && this.sent?.phase === 'working' && activity.phase === 'working' && !activity.groups) {
      due = Math.max(due, Math.min(this.seenAt + PAUSE_MS, this.changedAt + LONGEST_FREEZE_MS))
    }
    if (this.failures === 0 && this.sent?.phase === 'working' && activity.phase === 'idle') due = Math.max(due, this.seenAt + GAP_MS)
    if (due > now) this.wake(due - now)
    else void this.report(activity, key)
  }

  private wake(ms: number | undefined) {
    this.timer?.cancel()
    this.timer = ms === undefined ? undefined : this.after?.(ms, () => this.look())
  }

  private async report(activity: Activity, key: string) {
    this.timer?.cancel()
    this.isSending = true
    this.lastAt = this.clock()
    const { round } = this
    const isTaken = await this.send(activity).catch(() => false)
    this.isSending = false
    if (round !== this.round) return this.look()
    this.lastAt = this.clock()
    this.sent = activity
    // After a failure nobody knows what the service has.
    this.confirmed = isTaken ? key : undefined
    this.failures = isTaken ? 0 : this.failures + 1
    this.changedAt = undefined
    this.look()
  }
}
