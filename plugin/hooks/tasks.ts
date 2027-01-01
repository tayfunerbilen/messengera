import { clean, stepOf } from './activity'
import { tx } from './language'
import type { After } from './reporter'

/** Something that Claude started and does not wait for. It may go on for long after the turn. `now`: what a helper is doing. */
export type Task = { id: string; kind: 'run' | 'agent' | 'workflow' | 'watch' | 'other'; text: string; now?: string; since?: number }

/** As the Stop event lists them. */
export type Listed = { id: string; type: string; status: string; description: string; command?: string; name?: string }
export type Helper = { id: string; description: string; startTime: number }

const KINDS: Record<string, Task['kind']> = { shell: 'run', subagent: 'agent', workflow: 'workflow', monitor: 'watch' }
const STARTS: Record<string, Task['kind']> = { Bash: 'run', Agent: 'agent', Task: 'agent', Workflow: 'workflow', Monitor: 'watch' }
/** More would be a list nobody reads. */
const MOST = 20
/** Helpers change what they do all the time, and may do so for hours. */
const PAUSE_MS = 4_000

const general = (kind: Task['kind']) =>
  ({
    run: tx('Running a command', 'Komut çalıştırıyor'),
    agent: tx('Helper is working', 'Yardımcı çalışıyor'),
    workflow: tx('Helpers are working', 'Yardımcıları çalışıyor'),
    watch: tx('Keeping watch', 'Bir şeyi izliyor'),
    other: tx('Background task', 'Arka plan işi'),
  })[kind]

const text = (value: unknown) => (typeof value === 'string' && value ? value : undefined)

/** What goes on beside the conversation. */
export class Tasks {
  private all = new Map<string, Task>()
  private after: After | undefined
  private isWaiting = false
  private toldAt = 0
  private keep: ((tasks: Task[]) => void) | undefined
  private kept = ''

  constructor(private readonly tell: () => void = () => undefined, private readonly clock: () => number = Date.now) {}

  /** `keep` holds the list for the next copy of this plugin: nobody tells that one what runs already. */
  bind(after: After, keep?: (tasks: Task[]) => void) {
    this.after = after
    this.keep = keep
  }

  /** What the copy before a reload knew. */
  restore(tasks: readonly Task[]) {
    for (const task of tasks) if (!this.all.has(task.id)) this.put(task)
    this.changed()
  }

  private changed() {
    this.save()
    this.tell()
  }

  private save() {
    const tasks = [...this.all.values()].map(({ now, ...task }) => task)
    const text = JSON.stringify(tasks)
    if (text === this.kept || !this.keep) return
    this.kept = text
    this.keep(tasks)
  }

  get isEmpty() {
    return this.all.size === 0
  }

  get list(): readonly Task[] {
    return [...this.all.values()].slice(-MOST)
  }

  /** A call is over. Only the answer tells whether what it began goes on. */
  called(tool: string, input: Record<string, unknown>, answer: unknown) {
    if (tool === 'TaskStop') {
      const id = text(input.task_id) ?? text(input.shell_id)
      return void (id && this.remove(id))
    }
    const kind = STARTS[tool]
    if (!kind || typeof answer !== 'object' || answer === null) return
    const a = answer as Record<string, unknown>
    const id = text(a.backgroundTaskId) ?? (kind === 'agent' ? (a.isAsync === true ? text(a.agentId) : undefined) : kind === 'run' ? undefined : text(a.taskId))
    if (!id) return
    this.put({ id, kind, text: clean(input.description) ?? clean(a.summary) ?? clean(a.workflowName) ?? general(kind), since: this.clock() })
    this.changed()
  }

  /** The list at the end of a turn is complete. */
  listed(tasks: readonly Listed[]) {
    const running = tasks.filter(task => task.status === 'running')
    for (const id of [...this.all.keys()]) if (!running.some(task => task.id === id)) this.all.delete(id)
    for (const { id, type, description, command, name } of running) {
      if (this.all.has(id)) continue
      const kind = KINDS[type] ?? 'other'
      // Without a description the command stands in its place.
      this.put({ id, kind, text: (description === command ? undefined : clean(description)) ?? clean(name) ?? general(kind) })
    }
    this.changed()
  }

  /** Only between two turns: in a turn there are helpers that Claude waits for. */
  helpers(running: readonly Helper[]) {
    for (const { id, kind } of [...this.all.values()]) if (kind === 'agent' && !running.some(helper => helper.id === id)) this.all.delete(id)
    for (const { id, description, startTime } of running) {
      const known = this.all.get(id)
      if (!known) this.put({ id, kind: 'agent', text: clean(description) ?? general('agent'), since: startTime })
      else if (known.since === undefined) this.all.set(id, { ...known, since: startTime })
    }
    this.changed()
  }

  /** What a helper does. */
  does(id: string, tool: string, input: unknown) {
    const task = this.all.get(id)
    const step = task && stepOf(0, tool, input)
    if (!step) return
    this.all.set(id, { ...task, now: [step.text, step.object].filter(Boolean).join(' ') })
    if (this.isWaiting) return
    const tell = () => {
      this.isWaiting = false
      this.toldAt = this.clock()
      this.tell()
    }
    const rest = this.toldAt + PAUSE_MS - this.clock()
    if (rest <= 0 || !this.after) return tell()
    this.isWaiting = true
    this.after(rest, tell)
  }

  /** The notice that Claude gets. One that has no status only tells what a watch has seen. */
  heard(notice: string) {
    const id = /<task-id>([^<]+)<\/task-id>/.exec(notice)?.[1]
    if (id && /<status>[^<]+<\/status>/.test(notice)) this.remove(id)
  }

  clear() {
    this.all.clear()
    this.save()
  }

  private put(task: Task) {
    this.all.set(task.id, task)
  }

  private remove(id: string) {
    if (this.all.delete(id)) this.changed()
  }
}
