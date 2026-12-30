import type { TurnStepChunk } from 'claude-code'

import { activityText, Doing, isDescribed, THINKING, type Activity } from './activity'
import { Reporter, type After } from './reporter'


/** Without any sign of the model for so long, nothing is being written. */
const SILENCE_MS = 20_000
/** The dots wait for the bubbles before them, but not for a service that is away. */
const LONGEST_WAIT_MS = 20_000

/** Follows the main conversation step by step and keeps the phone's picture of it true. */
export class Live {
  readonly doing: Doing
  readonly reporter: Reporter
  private after: After | undefined
  isInStep = false
  private lastSign = 0
  private isWatching = false
  private isLooking = false
  /** Counts texts, so that the end of older ones does not end the dots of newer ones. */
  private texts = 0

  /** `sent` settles once the phone's service has every bubble so far. */
  constructor(
    send: (activity: Activity) => Promise<boolean>,
    private readonly sent: () => Promise<unknown>,
    private readonly clock: () => number = Date.now,
    read: (doing: Doing) => Activity = doing => doing.now(),
  ) {
    this.doing = new Doing(() => this.lookSoon(), clock)
    this.reporter = new Reporter(() => read(this.doing), send, clock)
  }

  /** One state often takes the place of another in two moves: what is between them never happened. */
  private lookSoon() {
    if (this.isLooking) return
    this.isLooking = true
    void Promise.resolve().then(() => {
      this.isLooking = false
      this.reporter.look()
    })
  }

  /** Timers belong to the session: those of a hook die with an Esc. */
  bind(after: After) {
    this.after = after
  }

  turnStarted() {
    this.isInStep = false
    this.texts += 1
    this.doing.end('writing', 'waitingForModel', 'background')
    this.doing.begin('working', { text: THINKING })
  }

  stepStarted() {
    this.isInStep = true
    this.lastSign = this.clock()
    // After a reload in the middle of a turn nothing else tells that Claude works.
    if (!this.doing.has('working')) this.doing.begin('working', { text: THINKING })
    this.watch()
  }

  /** Runs for every piece of an answer, so it does next to nothing. */
  chunk(piece: TurnStepChunk, isForPhone: boolean) {
    this.lastSign = this.clock()
    if (this.doing.has('waitingForModel')) this.doing.end('waitingForModel')
    if (piece.kind === 'text') {
      if (!isForPhone || !piece.text.trim()) return
      this.texts += 1
      this.doing.begin('writing')
    } else if (piece.kind === 'thinking' || piece.kind === 'tool') {
      this.stopWriting()
      // What a command is for comes at the end of the step. The arguments of the others can be long: a whole file.
      if (piece.kind === 'tool' && !isDescribed(piece.name)) this.doing.begin('working', activityText([piece]))
    }
  }

  /** Without tools the last bubble goes out with the end of the turn, and the dots go after it. */
  stepEnded(tools: readonly { name: string; input: unknown }[]) {
    this.isInStep = false
    this.doing.end('waitingForModel')
    if (tools.length === 0) return
    this.stopWriting()
    this.doing.begin('working', activityText(tools))
  }

  toolsEnded() {
    if (this.doing.has('working')) this.doing.begin('working', { text: THINKING })
  }

  /** `isAsking`: the last words come with a question a moment later. `stopWriting` ends the dots then. */
  async turnEnded(isAsking: boolean, isOver: () => boolean) {
    this.isInStep = false
    const { texts } = this
    await this.bubblesSent()
    if (!isOver() || texts !== this.texts) return
    this.doing.end('waitingForModel', 'working')
    if (!isAsking) this.doing.end('writing')
  }

  stopWriting() {
    if (!this.doing.has('writing')) return
    const { texts } = this
    void this.bubblesSent().then(() => {
      if (texts === this.texts) this.doing.end('writing')
    })
  }

  private bubblesSent() {
    return new Promise<void>(resolve => {
      const late = this.after?.(LONGEST_WAIT_MS, resolve)
      void this.sent().then(() => {
        late?.cancel()
        resolve()
      })
    })
  }

  /** One timer for a whole answer, not one for each piece. */
  private watch() {
    if (this.isWatching || !this.after) return
    this.isWatching = true
    const look = () => {
      this.isWatching = false
      if (!this.isInStep && !this.doing.has('writing')) return
      const quiet = this.clock() - this.lastSign
      if (quiet >= SILENCE_MS) {
        this.doing.end('writing')
        if (!this.isInStep) return
        this.doing.begin('waitingForModel', {}, this.lastSign)
      }
      this.isWatching = true
      this.after?.(quiet >= SILENCE_MS ? SILENCE_MS : SILENCE_MS - quiet, look)
    }
    this.after(SILENCE_MS, look)
  }
}
