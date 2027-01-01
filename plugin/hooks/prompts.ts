import type { Session } from './session'
import { asLate } from './words'
import type { CallmeMessage } from '../types'

/** What the user wrote or decided on the phone, on its way into the conversation. */
export type Prompt = {
  /** The id of the chat message; an answer to a question has one of its own. */
  id: string
  /** What Claude reads when it gets the words right away. */
  now: string
  /** The same for later, when they could be taken for the answer to something newer. */
  later: string
  /** When it was written. */
  at: number
  /** Starts a turn of its own instead of entering the running one. */
  isAlone?: true
  /** The service does not know it as a chat message, so it hears nothing about it and does not offer it again. */
  isOwn?: true
  /** The words of this plugin, not the user's. */
  isFromPlugin?: true
  /** The subagent that reads it, as the answer to its dialog. */
  agentId?: string
}

/**
 * `kept`: not given to the session yet. `queued`: Claude Code holds it until the next step.
 * `refused`: the person stopped Claude at the Mac, so it takes nothing for now. `entered`: in the conversation, but no request to the model has begun since.
 * `withdrawn`: it must not enter any more.
 */
type Step = 'kept' | 'queued' | 'refused' | 'entered' | 'withdrawn'

/** `isUncertain`: left by version 0.5.0, which did not note whether Claude Code holds it. It goes in once more only if the service still offers it. */
type Waiting = Prompt & { step: Step; text?: string; errors: number; isDelayed: boolean; isOrphan?: boolean; isSettling?: boolean; inTool?: boolean; isUncertain?: boolean }

type Claude = {
  /** Claude works, or its last question has not reached the phone yet. */
  isBusy: () => boolean
  /** A usage limit stands: everything would fail until it ends. */
  isLimited: () => boolean
  /** The person has just stopped Claude and typed nothing since. */
  wasStopped: () => boolean
  isRefusing: (isIt: boolean) => void
  /** Claude Code or another plugin does not want these words. */
  lost: (prompt: Prompt) => void
}

/** The two refusals after a stop at the Mac. They cost nothing and mean: not now. */
const IS_STOPPED = /session was stopped|removed from the queue/

const MOST_ERRORS = 5
const KEPT_ENTRIES = 50
/** The service gives a message up after seven days. */
const LONGEST_WAIT_MS = 8 * 86_400_000

/**
 * Brings words from the phone into the conversation: each once, in the order they were written.
 * A message counts as read when the first request to the model begins after it entered, never before.
 */
export class Prompts {
  private list: Waiting[] = []
  private writes: Promise<unknown> = Promise.resolve()
  /** Settled, but the service does not know it yet and may offer them again. */
  private untold = new Set<string>()
  /** Claude Code still holds these, although they were withdrawn. It offers no way to take them back, so they are stopped at the door. */
  private strays = new Set<Waiting>()
  private flushing: { cancel: () => void } | undefined

  constructor(private readonly claude: Claude) {}

  private session!: Session

  /**
   * Takes up what an earlier copy of this plugin left. Claude Code still holds what that one queued.
   * In a new process it holds nothing: there the service offers its messages again, and only the plugin's own come from here.
   */
  async restore(session: Session) {
    this.session = session
    const queued = await session.queued()
    for (const entry of await session.received()) {
      if (entry.delivered !== undefined || entry.text === undefined || this.list.some(p => p.id === entry.id)) continue
      // Only version 0.5.0 kept no time. It kept no queue either, so this may be the process that holds the words.
      const isUncertain = !queued && entry.at === undefined
      const isQueued = isUncertain || queued?.includes(entry.id) === true
      if (!queued && !isUncertain && !entry.isOwn && !entry.isEntered) continue
      const { id, text, later = text, at = Date.now(), isAlone, isOwn, isFromPlugin } = entry
      this.list.push({ id, now: later, later, at, isAlone, isOwn, isFromPlugin, text, step: entry.isEntered ? 'entered' : isQueued ? 'queued' : 'kept', errors: 0, isDelayed: true, isOrphan: isQueued, isUncertain })
    }
    await this.saveQueue()
    // With their time, or the next word would push them out.
    for (const p of this.list) if (p.isUncertain) await this.save(p)
    this.flush()
  }

  /** The process goes on with another conversation. */
  async clear() {
    // What has not entered stays unread, and comes again when its own conversation goes on.
    this.withdraw(() => true)
    this.list = []
    this.claude.isRefusing(false)
    await this.writes
    await this.session?.keepQueued(null)
  }

  /** Calls are off, and the phone is told that its waiting messages fail: none of them may enter later. What the user decided there still does. */
  async giveUp() {
    const given = this.withdraw(p => !p.isOwn)
    if (given.length === 0) return
    this.showRefusal()
    void this.saveQueue()
    await Promise.all(given.map(({ id }) => this.write(id, { id, delivered: false })))
  }

  private withdraw(isMeant: (p: Waiting) => boolean) {
    const gone = this.list.filter(p => p.step !== 'entered' && isMeant(p))
    for (const p of gone) {
      if (p.step === 'queued') this.strays.add(p)
      p.step = 'withdrawn'
    }
    this.list = this.list.filter(p => !gone.includes(p))
    return gone
  }

  /** Whether this prompt was withdrawn while Claude Code held it. Asked once for each that comes, after `find`. */
  isStray(text: string) {
    const stray = [...this.strays].find(p => p.text === text)
    return stray !== undefined && this.strays.delete(stray)
  }

  /** What became of a message that the service offers. An earlier process may have received it and never brought it in: then only `at` is known. */
  async known(id: string): Promise<{ isOnItsWay?: boolean; delivered?: boolean; at?: number }> {
    const waiting = this.list.find(p => p.id === id)
    if (waiting) waiting.isUncertain = false
    if (waiting || this.untold.has(id)) return { isOnItsWay: true }
    return (await this.session.received()).find(m => m.id === id) ?? {}
  }

  async add(prompt: Prompt) {
    const waiting: Waiting = { ...prompt, step: 'kept', errors: 0, isDelayed: this.claude.isLimited() }
    this.list.push(waiting)
    await this.save(waiting)
    this.flush()
  }

  /** The words went into an open dialog or call: Claude reads them as the result of that tool. */
  async addToTool(prompt: Prompt) {
    const waiting: Waiting = { ...prompt, step: 'entered', errors: 0, isDelayed: false, inTool: true }
    this.list.push(waiting)
    await this.save(waiting)
  }

  /** Whether anything is still outside of the conversation. */
  isWaiting() {
    return this.list.some(p => p.step !== 'entered')
  }

  /** `queued`: it enters by itself when a turn ends. `coming`: it will be queued in a moment. */
  progress(id: string): 'queued' | 'coming' | undefined {
    const step = this.list.find(p => p.id === id)?.step
    return step === 'queued' ? 'queued' : step === 'kept' && !this.claude.isLimited() ? 'coming' : undefined
  }

  get isEmpty() {
    return this.list.length === 0
  }

  /** Gives the session everything that waits, in order. In a timer, because inside a hook Claude Code refuses it. */
  flush(ms = 0) {
    // A pending one is never put off.
    if (!this.isWaiting() || (this.flushing && ms > 0)) return
    this.flushing?.cancel()
    this.flushing = this.session.after(ms, () => {
      this.flushing = undefined
      if (this.claude.isLimited()) return
      for (const p of this.list) if (p.step === 'kept' || p.step === 'refused') this.submit(p)
    })
  }

  private submit(p: Waiting) {
    // An instruction must not overtake an earlier one that waits for the end of the turn.
    const isAlone = this.list.slice(0, this.list.indexOf(p) + 1).some(q => q.isAlone && q.step !== 'entered')
    p.text = asLate(p.isDelayed || this.claude.isBusy() ? p.later : p.now, p.at)
    p.step = 'queued'
    p.isOrphan = false
    p.isDelayed = true
    void this.save(p)
    void this.saveQueue()
    this.session.submit({ text: p.text, ...(!p.isFromPlugin && { asUser: true }), ...(!isAlone && { wait: false }) }).then(
      entered => (entered.drop === undefined ? this.enter(p) : this.refuse(p, entered.drop)),
      () => this.fail(p),
    ).finally(() => this.strays.delete(p))
  }

  /** The prompt of ours that is entering now. */
  find(text: string): Waiting | undefined {
    return this.list.find(p => p.step === 'queued' && p.text === text)
  }

  enter(p: Waiting) {
    if (p.step !== 'queued') return
    p.step = 'entered'
    this.showRefusal()
    void this.save(p)
    void this.saveQueue()
  }

  /** A request to the model begins: it holds everything that has entered so far. */
  read(agentId?: string) {
    const read = this.list.filter(p => p.step === 'entered' && p.agentId === agentId)
    for (const p of read) void this.settle(p, true)
    if (read.some(p => p.text !== undefined) && this.list.some(p => p.step === 'queued')) void this.readTogether(read).catch(() => undefined)
  }

  /**
   * The Claude app makes one message of all that waited for the end of a turn, and tells only of the last of them that it entered.
   * The others would count as unread, and come again after the next reload.
   */
  private async readTogether(read: readonly Waiting[]) {
    const said = await this.session.said()
    for (const { text } of read) {
      if (text === undefined) continue
      let rest = said.findLast(message => message.includes(text))?.replace(text, '')
      for (const p of this.list.filter(q => q.step === 'queued' && q.text).sort((a, b) => b.text!.length - a.text!.length)) {
        if (!rest || !`\n${rest}\n`.includes(`\n${p.text}\n`)) continue
        rest = rest.replace(p.text!, '')
        void this.settle(p, true)
      }
    }
  }

  /** The end of a turn: the results of its tools are part of the conversation. */
  readInTools() {
    for (const p of [...this.list]) if (p.inTool) void this.settle(p, true)
  }

  private refuse(p: Waiting, drop: string) {
    if (p.step !== 'queued') return
    if (IS_STOPPED.test(drop)) return this.putBack(p)
    // The stop itself is told a moment after the refusal, in case Claude Code words that one differently some day.
    this.session.after(1_000, () => {
      if (p.step !== 'queued') return
      if (this.claude.wasStopped()) this.putBack(p)
      else void this.settle(p, false)
    })
  }

  /** Being refused after a stop is no error, however often it happens. */
  private putBack(p: Waiting) {
    p.step = 'refused'
    p.errors = 0
    void this.saveQueue()
    this.showRefusal()
  }

  private fail(p: Waiting) {
    if (p.step !== 'queued') return
    p.errors += 1
    if (p.errors >= MOST_ERRORS) return void this.settle(p, false)
    p.step = 'kept'
    void this.saveQueue()
    this.session.after(2_000 * p.errors, () => this.flush())
  }

  /** The person stopped Claude: what an earlier copy of this plugin had queued is gone, and nobody was told. */
  dropOrphans() {
    for (const p of this.list) if (p.isOrphan && !p.isUncertain && p.step === 'queued') this.putBack(p)
  }

  /** Idle means that Claude Code holds nothing any more: an earlier copy's prompt has entered unseen, or it is lost. */
  async findOrphans() {
    const orphans = this.list.filter(p => p.isOrphan && p.step === 'queued')
    if (orphans.length === 0) return
    const said = await this.session.said()
    for (const p of orphans) {
      if (p.step !== 'queued') continue
      if (said.some(text => text.includes(p.text!))) void this.settle(p, true)
      // Given up long ago perhaps. If not, the service offers it again.
      else if (p.isUncertain) this.list = this.list.filter(q => q !== p)
      else p.step = 'kept'
    }
    this.flush()
  }

  /** Not asked while a new try is under way: until something enters, the last refusal still stands. */
  private showRefusal() {
    this.claude.isRefusing(this.list.some(p => p.step === 'refused'))
  }

  private async settle(p: Waiting, delivered: boolean) {
    if (p.isSettling) return
    p.isSettling = true
    this.untold.add(p.id)
    this.list = this.list.filter(q => q !== p)
    this.showRefusal()
    void this.saveQueue()
    await this.write(p.id, { id: p.id, delivered })
    if (!delivered) this.claude.lost(p)
    if (!p.isOwn) await this.session.acknowledge(p.id, delivered)
    this.untold.delete(p.id)
  }

  private save({ id, text, now, later, at, isAlone, isOwn, isFromPlugin, step, inTool }: Waiting) {
    const words = text ?? now
    return this.write(id, {
      id,
      text: words,
      at,
      ...(later !== words && { later }),
      ...(isAlone && { isAlone }),
      ...(isOwn && { isOwn }),
      ...(isFromPlugin && { isFromPlugin }),
      // The result of a tool is only safe once the turn goes on.
      ...(step === 'entered' && !inTool && { isEntered: true as const }),
    })
  }

  /** One after the other: two of them at once would undo each other. */
  private write(id: string, entry: CallmeMessage) {
    const { session } = this
    const written = this.writes.then(async () => {
      const others = (await session.received()).filter(m => m.id !== id)
      const settled = others.filter(m => m.delivered !== undefined).slice(-KEPT_ENTRIES)
      const waits = (m: CallmeMessage) => m.delivered === undefined && (m.at ?? 0) > Date.now() - LONGEST_WAIT_MS
      await session.keepReceived([...others.filter(m => waits(m) || settled.includes(m)), entry])
    })
    this.writes = written.catch(() => undefined)
    return this.writes
  }

  private saveQueue() {
    const { session } = this
    this.writes = this.writes
      .then(() => session.keepQueued(this.list.filter(p => p.step === 'queued').map(p => p.id)))
      .catch(() => undefined)
    return this.writes
  }
}
