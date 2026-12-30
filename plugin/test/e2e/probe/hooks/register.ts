import type { EngineInterface, Register } from 'claude-code'

// Records every event of the main loop in $PROBE_DIR/events-<copy>.jsonl and does what the files in $PROBE_DIR/do say:
// {"op": "submit", "text": "…", "wait": false}, {"op": "abort"}, or {"op": "arm", "event": "turn.start", "then": {…}}:
// the same, but in the moment that event is seen next.

let dir = ''
let turnId: string | undefined
const rows: string[] = []
/** A reloaded copy writes a file of its own. */
const copy = Date.now()
const armed = new Map<string, Record<string, unknown>>()
let writing: Promise<void> = Promise.resolve()

function note($: EngineInterface, event: string, more: Record<string, unknown> = {}) {
  rows.push(JSON.stringify({ at: Date.now() / 1000, event, ...more }))
  if (dir) writing = writing.then(() => $.fs.write(`${dir}/events-${copy}.jsonl`, rows.join('\n') + '\n')).catch(() => undefined)
  const task = armed.get(event)
  armed.delete(event)
  if (task) task.defer === undefined ? act($, task) : $.clock.after(Number(task.defer), () => act($, task))
}

const reasonOf = (error: unknown) => (error instanceof Error ? error.message : String(error))

function act($: EngineInterface, task: Record<string, unknown>) {
  const { op, defer, ...args } = task
  if (op === 'arm') return void armed.set(String(args.event), args.then as Record<string, unknown>)
  note($, `${op}:call`, args)
  const work = op === 'abort' ? $.turn.abort({ turnId: turnId ?? 'none' }) : $.prompt.submit(args as never)
  work.then(
    value => note($, `${op}:resolved`, { text: args.text, value }),
    error => note($, `${op}:rejected`, { text: args.text, error: reasonOf(error) }),
  )
}

async function look($: EngineInterface) {
  const found = (await $.fs.list(`${dir}/do`)).map(entry => entry.name).filter(name => name.endsWith('.json')).sort()
  for (const name of found) {
    const tasks = JSON.parse(await $.fs.read(`${dir}/do/${name}`))
    await $.fs.remove(`${dir}/do/${name}`)
    // Several in one file: called in the same moment.
    for (const task of [tasks].flat()) act($, task)
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    dir = (await $.env.get('PROBE_DIR')) ?? ''
    note($, 'session.start', { version: await $.session.version().then(v => v.version, reasonOf) })
    const again = () => $.clock.after(50, () => void look($).catch(() => undefined).then(again))
    again()
    return next(e)
  })

  on('prompt.submit', async ($, e, next) => {
    note($, 'prompt.submit:in', { text: e.text.slice(0, 60), origin: e.origin, turnId: e.turnId, wait: e.wait, isMeta: e.isMeta })
    const isOurs = e.origin.kind === 'plugin'
    const entered = await next(isOurs ? { ...e, context: [...(e.context ?? []), `HOOKCTX(${e.text})`] } : e)
    note($, 'prompt.submit:out', { text: e.text.slice(0, 60), drop: entered.drop, context: entered.context })
    return entered
  })

  on('classic.UserPromptSubmit', async ($, e, next) => {
    note($, 'classic.UserPromptSubmit:in', { text: e.prompt.slice(0, 60) })
    const beneath = await next(e)
    note($, 'classic.UserPromptSubmit:out', { text: e.prompt.slice(0, 60) })
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), `CLASSICCTX(${e.prompt.slice(0, 60)})`] }
  })

  on('turn.start', async ($, e, next) => {
    if (e.agentId === undefined) {
      turnId = e.turnId
      note($, 'turn.start', { turnId, text: e.text.slice(0, 60) })
    }
    return next(e)
  })

  on('turn.step', async function* ($, e, next) {
    if (e.agentId !== undefined) return yield* next(e)
    note($, 'turn.step:in', { turnId: e.turnId, index: e.index, messageCount: e.messageCount })
    const pieces = next(e)
    let isFirst = true
    let result
    for (;;) {
      const piece = await pieces.next()
      if (piece.done) {
        result = piece.value
        break
      }
      if (isFirst) note($, 'turn.step:first', { index: e.index, kind: piece.value.kind })
      isFirst = false
      yield piece.value
    }
    note($, 'turn.step:out', { index: e.index, answer: result.answer.slice(0, 40), tools: result.toolUses.length, stop: result.stopReason })
    return result
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) note($, 'turn.complete', { turnId: e.turnId, reason: e.reason })
    return next(e)
  })

  on('session.state', async ($, e, next) => {
    note($, 'session.state', { status: e.status, waitingFor: e.status === 'waiting' ? e.waitingFor : undefined })
    return next(e)
  })

  on('classic.Interrupt', async ($, e, next) => {
    note($, 'classic.Interrupt', { source: e.source, reason: e.reason, via: e.via })
    return next(e)
  })

  on('classic.PostToolBatch', async ($, e, next) => {
    if (e.agent_id === undefined) note($, 'classic.PostToolBatch')
    return next(e)
  })

  on('classic.Stop', async ($, e, next) => {
    note($, 'classic.Stop')
    return next(e)
  })
}
