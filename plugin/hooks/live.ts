import type { TurnStepChunk } from 'claude-code'

import { activityText, Doing, isDescribed, stepOf, thinking, type Activity, type Step, type StepGroup } from './activity'
import { newId } from './era'
import { Reporter, type After } from './reporter'
import { Tasks, type Task } from './tasks'

/** Without any sign of the model for so long, nothing is being written. */
const SILENCE_MS = 20_000
/** The dots wait for the bubbles before them, but not for a service that is away. */
const LONGEST_WAIT_MS = 20_000
/** Of one group. The phone shows the last few and the others on demand. */
const MOST_STEPS = 60
/** Told once more with each report, until newer ones follow: a single one may get lost. */
const KEPT_GROUPS = 3
/** With their answer something new begins. */
const ASKS = /^(AskUserQuestion|ExitPlanMode|mcp__callme__call_user)$/

type Tracked = { step: Step; tool: string; input: unknown }

/** Follows the main conversation step by step and keeps the phone's picture of it true. */
export class Live {
  readonly doing: Doing
  readonly reporter: Reporter
  readonly tasks: Tasks
  private after: After | undefined
  isInStep = false
  private lastSign = 0
  private isWatching = false
  private isLooking = false
  /** Counts texts, so that the end of older ones does not end the dots of newer ones. */
  private texts = 0
  /** What is done since Claude's last words. */
  private steps: Tracked[] = []
  private group: Omit<StepGroup, 'steps'> | undefined
  private closed: StepGroup[] = []
  /** The last bubble of this turn. */
  private bubble: string | undefined
  private stepCount = 0
  /** Calls that began before their step was over. */
  private early: { id: string; tool: string; isDone: boolean }[] = []

  /** `sent` settles once the phone's service has every bubble so far. */
  constructor(
    send: (activity: Activity) => Promise<boolean>,
    private readonly sent: () => Promise<unknown>,
    private readonly clock: () => number = Date.now,
    read: (doing: Doing) => Activity = doing => doing.now(),
  ) {
    this.doing = new Doing(() => this.lookSoon(), clock)
    this.tasks = new Tasks(() => this.lookSoon(), clock)
    this.reporter = new Reporter(() => this.withSteps(read(this.doing)), send, clock)
  }

  private withSteps(activity: Activity): Activity {
    const open = this.group && { ...this.group, steps: this.steps.map(({ step }) => step) }
    const groups = open ? [...this.closed, open] : this.closed
    const { list } = this.tasks
    return { ...activity, ...(groups.length > 0 && { groups }), ...(list.length > 0 && activity.phase !== 'idle' && { tasks: list }) }
  }

  /** Words went to the phone: what comes now belongs below them. */
  said(bubble: string | undefined) {
    this.closeGroup()
    this.bubble = bubble
  }

  private closeGroup() {
    if (!this.group) return
    this.endSteps(() => true)
    this.closed = [...this.closed, { ...this.group, until: this.clock(), steps: this.steps.map(({ step }) => step) }].slice(-KEPT_GROUPS)
    this.group = undefined
    this.steps = []
    this.lookSoon()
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
  bind(after: After, keep?: (tasks: Task[]) => void) {
    this.after = after
    this.tasks.bind(after, keep)
  }

  turnStarted() {
    this.isInStep = false
    this.texts += 1
    this.said(undefined)
    this.early = []
    this.doing.end('writing', 'waitingForModel', 'background')
    this.doing.begin('working', { text: thinking() })
  }

  stepStarted() {
    this.isInStep = true
    this.lastSign = this.clock()
    // After a reload in the middle of a turn nothing else tells that Claude works.
    if (!this.doing.has('working')) this.doing.begin('working', { text: thinking() })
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
    for (const { name, input } of tools) {
      const begun = this.early.find(call => call.tool === name)
      this.early = this.early.filter(call => call !== begun)
      const step = stepOf(++this.stepCount, name, input, begun?.isDone)
      if (step) this.steps.push({ step: { ...step, ...(begun ? { toolUse: begun.id } : {}) }, tool: name, input })
    }
    this.early = []
    this.steps = this.steps.slice(-MOST_STEPS)
    if (this.steps.length > 0) this.group ??= { id: newId(), ...(this.bubble ? { after: this.bubble } : {}), since: this.clock() }
    this.doing.begin('working', activityText(tools))
    this.lookSoon()
  }

  /** Only a call has the id by which the Mac finds it again. */
  callBegan(id: string, tool: string) {
    const i = this.steps.findIndex(one => one.tool === tool && !one.step.isDone && !one.step.toolUse)
    const one = this.steps[i]
    if (!one) return void this.early.push({ id, tool, isDone: false })
    this.steps = this.steps.with(i, { ...one, step: { ...one.step, toolUse: id } })
    this.lookSoon()
  }

  callEnded(id: string, tool: string) {
    this.early = this.early.map(call => (call.id === id ? { ...call, isDone: true } : call))
    this.endSteps(step => step.toolUse === id)
    if (ASKS.test(tool)) this.said(undefined)
  }

  /** The arguments can be a whole file: they are kept no longer than needed. */
  private endSteps(isOver: (step: Step) => boolean) {
    this.steps = this.steps.map(one =>
      one.step.isDone || !isOver(one.step) ? one : { step: { ...one.step, ...stepOf(one.step.id, one.tool, one.input, true) }, tool: one.tool, input: undefined },
    )
    this.lookSoon()
  }

  toolsEnded() {
    this.endSteps(() => true)
    if (this.doing.has('working')) this.doing.begin('working', { text: thinking() })
  }

  /** `isAsking`: the last words come with a question a moment later. `stopWriting` ends the dots then. */
  async turnEnded(isAsking: boolean, isOver: () => boolean) {
    this.isInStep = false
    const { texts } = this
    await this.bubblesSent()
    if (!isOver() || texts !== this.texts) return
    this.closeGroup()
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
