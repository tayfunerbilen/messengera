import { tx } from './language'

/** What Claude works with. A missing part is not known, or this model does not have it. */
export type Tuning = { model?: string; effort?: string; ultracode?: boolean }

/** What the user has chosen on the phone. `expected`: the full name of the model that has to be there afterwards. */
export type TuningOrder = Tuning & { id: string; expected?: string }

type Run = (command: string, args: string) => Promise<string | undefined>

/** `claude-opus-5-6[1m]` is the same model with a larger window. */
const plain = (model: string) => model.replace(/\[.*$/, '')

// What Claude Code answers when it has done it. A refusal is an answer too, and no error: "Ultracode isn't available on …".
const isEffort = (text: string | undefined, level: string) => new RegExp(`\\beffort level (set )?to ${level}\\b`, 'i').test(text ?? '')
const ultracodeSaid = (text: string | undefined) => {
  const said = /\bultracode (on|off)\b/i.exec(text ?? '')?.[1]
  return said === undefined ? undefined : said.toLowerCase() === 'on'
}

const said = (error: unknown) => String(error instanceof Error ? error.message : error).slice(0, 160)

/** Changes the session with Claude Code's own commands, for this session alone. Returns what did not work, in words for the user. */
export async function carryOut(order: TuningOrder, run: Run, model: () => Promise<string>, sleep: (ms: number) => Promise<unknown>): Promise<{ changed: Tuning; problem?: string }> {
  const changed: Tuning = {}
  const problems: string[] = []
  const step = async (what: string, command: string, args: string, isDone: (text: string | undefined) => Promise<boolean> | boolean) => {
    try {
      const text = await run(command, args)
      if (await isDone(text)) return true
      problems.push(`${what} ${tx("didn't change", 'değişmedi')}${text ? `: ${text.trim().slice(0, 160)}` : '.'}`)
    } catch (error) {
      problems.push(`${what} ${tx("didn't change", 'değişmedi')}: ${said(error)}`)
    }
    return false
  }
  // The model first: how hard it can think depends on it.
  const before = order.model === undefined ? '' : plain(await model())
  if (order.model !== undefined) await step(tx('The model', 'Model'), 'model', order.model, async text => {
    // Not every model has it.
    const is = ultracodeSaid(text)
    if (is !== undefined) changed.ultracode = is
    const isSaid = /^\s*set model to\b/i.test(text ?? '')
    // The session itself names it a moment later.
    for (let tries = 0; tries < 10; tries++) {
      const now = plain(await model())
      if (now === order.expected || (isSaid && order.expected === undefined && now !== before)) return true
      if (!isSaid) return false
      await sleep(100)
    }
    return true
  })
  if (order.effort !== undefined && (await step(tx('The effort', 'Efor'), 'effort', order.effort, text => isEffort(text, order.effort ?? '')))) changed.effort = order.effort
  if (order.ultracode !== undefined && (await step('Ultracode', 'effort', `ultracode ${order.ultracode ? 'on' : 'off'}`, text => ultracodeSaid(text) === order.ultracode))) changed.ultracode = order.ultracode
  return { changed, ...(problems.length > 0 && { problem: problems.join(' ') }) }
}

/** What a command typed on the Mac has changed. The model is asked of the session itself. */
export function changeIn(command: string, args: string | undefined, text: string | undefined): Tuning | undefined {
  const ultracode = ultracodeSaid(text)
  if (command === 'model') return ultracode === undefined ? {} : { ultracode }
  if (command !== 'effort') return undefined
  const word = args?.trim().toLowerCase().split(/\s+/)[0] ?? ''
  if (word === 'ultracode') return ultracode === undefined ? undefined : { ultracode }
  return /^[a-z]{1,16}$/.test(word) && word !== 'auto' && isEffort(text, word) ? { effort: word } : undefined
}

/** Claude Code tells Claude when it begins and ends. */
export const ultracodeIn = (type: string): boolean | undefined => (type === 'ultra_effort_enter' ? true : type === 'ultra_effort_exit' ? false : undefined)
