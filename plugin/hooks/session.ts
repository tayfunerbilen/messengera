import type { CommandRunArgs, EngineInterface, PromptSubmitArgs, PluginState } from 'claude-code'

import { era, insist } from './era'
import type { Tuning } from './tuning'

type State = PluginState['callme']

const RECEIVED = { plugin: 'callme', key: 'received' } as const
const QUEUED = { plugin: 'callme', key: 'queued' } as const
const TURN = { plugin: 'callme', key: 'turn' } as const
const COMMAND = { plugin: 'callme', key: 'command' } as const
const TUNING = { plugin: 'callme', key: 'tuning' } as const
const TASKS = { plugin: 'callme', key: 'tasks' } as const
const LIMIT = { plugin: 'callme', key: 'limit' } as const

/**
 * What goes on beside the hooks, for the whole session.
 * Made once from the `$` of session.start: the one of any other hook fails after an Esc until that hook has returned.
 */
export function sessionOf($: EngineInterface) {
  return {
    after: (ms: number, run: () => void) => $.clock.after(ms, run),
    sleep: (ms: number) => $.clock.sleep(ms),
    abort: (turnId: string) => $.turn.abort({ turnId }),

    submit: (args: PromptSubmitArgs) => $.prompt.submit(args),
    commands: async () => (await $.command.list()).map(c => c.name),
    reload: async () => (await era($, 'reload', { sessionId: await $.session.id() })).value?.isTaken === true,
    run: (args: CommandRunArgs) => $.command.run(args),
    command: async () => (await $.state.get(COMMAND)).value ?? undefined,
    keepCommand: (command: State['command']) => $.state.set(COMMAND, command),
    /** What the user has said so far, by the conversation itself. */
    said: async () => (await $.session.messages()).filter(m => m.role === 'user').map(m => m.text),
    acknowledge: (messageId: string, delivered: boolean) =>
      insist($, 'ack', { messageId, delivered, ...(!delivered && { reason: 'refused' as const }) }),

    /** Undefined in a new process. */
    tuning: async () => (await $.state.get(TUNING)).value ?? undefined,
    keepTuning: (tuning: State['tuning']) => $.state.set(TUNING, tuning),
    model: () => $.session.model(),
    tellTuning: async (tuning: Tuning, done?: string, problem?: string) => insist($, 'tuning', { sessionId: await $.session.id(), ...tuning, ...(done && { done }), ...(problem && { problem }) }),

    received: async () => (await $.state.get(RECEIVED)).value ?? [],
    keepReceived: (list: State['received']) => $.state.set(RECEIVED, list, { lasts: 'transcript' }),
    /** Undefined in a new process. */
    queued: async () => (await $.state.get(QUEUED)).value ?? undefined,
    keepQueued: (ids: State['queued']) => $.state.set(QUEUED, ids),
    turn: async () => (await $.state.get(TURN)).value ?? undefined,
    keepTurn: (id: State['turn']) => $.state.set(TURN, id),
    /** Undefined in a new process, where none of them runs any more. */
    tasks: async () => (await $.state.get(TASKS)).value ?? [],
    keepTasks: (tasks: State['tasks']) => $.state.set(TASKS, tasks),
    limit: async () => (await $.state.get(LIMIT)).value ?? undefined,
    keepLimit: (limit: State['limit']) => $.state.set(LIMIT, limit, { lasts: 'transcript' }),
  }
}

export type Session = ReturnType<typeof sessionOf>
