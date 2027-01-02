import type { EngineInterface } from 'claude-code'

import type { Activity } from './activity'
import type { Tuning, TuningOrder } from './tuning'

export type Verdict = 'allow' | 'deny' | 'answer' | 'instruct'

/** The user's decision, as `era plugin wait` prints it. */
export type Outcome = {
  verdict: Verdict
  choiceId?: string
  choiceLabel?: string
  answers?: Record<string, string[]>
  text?: string
  spoken: boolean
}

export type Choice = { id: string; label: string; detail?: string }

export type Question = { id: string; header?: string; choices: Choice[]; allowsMultiple: boolean }

/** What a hook asks the service to bring to the phone; the session's id and folder are added on the way. */
export type Draft = {
  kind: 'call' | 'permission' | 'question' | 'plan' | 'stopped'
  title?: string
  summary?: string
  prompt?: string
  detail?: string
  /** What of the detail the chat does not show yet; missing when it shows nothing of it. */
  newDetail?: string
  toolName?: string
  toolInput?: unknown
  choices?: Choice[]
  questions?: Question[]
  images?: string[]
  risk?: 'low' | 'medium' | 'high'
  /** Words for the yes button. The service leaves it out for high risk and for choices. */
  yesLabel?: string
  /** It is about something to look at live. An older service rings all the same. */
  live?: boolean
  /** The answer still counts when this process has ended: the next one brings it as a message. */
  outlives?: true
  /** Only for `stopped`: it waits in the chat and does not ring, because the user was just on the phone about it. An older service rings. */
  quiet?: true
}

/** `at`: when it was written, if the service says so. */
/** `isNow`: said in a call that still goes on. The user waits for it, so it does not wait for the end of the turn. */
export type InboxMessage = { id: string; text: string; requestId?: string; at?: number; isNow?: boolean }

/** A file the service did not take. `file` is its name, `reason` a sentence in the language of the phone. */
export type RefusedFile = { file: string; reason: string }

export type Commands = {
  /** `working` is only for a service that does not know `activity`. `endReason` comes with `online: false`: the service takes all requests of the session back. */
  /** `account`: the one the session uses, so that the phone can name the copy of Claude it runs in. */
  /** `isHere`: the user has just written on the Mac. `language`: that of the phone; an older service, which speaks only Turkish, does not name it. */
  session: [
    { sessionId: string; cwd: string; enabled: boolean; online: boolean; working?: boolean; endReason?: 'closed' | 'reload'; account?: string; isHere?: boolean },
    { enabled: boolean; phonePaired: boolean; language?: string },
  ]
  /** What the user has set about new sessions. An older service does not know it. */
  starts: [object, { isAutomatic: boolean }]
  activity: [Activity & { sessionId: string; cwd: string }, object]
  /** The same `requestId` again changes nothing and gets the same reply. An older service makes an id of its own. */
  request: [Draft & { sessionId: string; cwd: string; requestId?: string }, { requestId: string }]
  wait: [
    { requestId: string; timeoutMs: number },
    { status: 'waiting' | 'expired' | 'cancelled' | 'resolvedLocally' } | { status: 'decided'; outcome: Outcome },
  ]
  /** `by: 'chat'`: a message from the phone's chat was taken as the answer. */
  cancel: [({ requestId: string } | { sessionId: string }) & { reason: 'resolvedLocally' | 'cancelled'; by?: 'chat' }, object]
  /**
   * A new process goes on with the session. Takes back what the last one asked and cannot hear any more, except the newest question that `outlives` it:
   * that one is open, or was answered when nobody waited. An older service does not know it.
   */
  takeup: [{ sessionId: string }, { requestId?: string; question?: string; wasCut?: boolean }]
  /** `urgent`: waiting messages that Claude shall read now, whatever it does. */
  /** `tuning`: what the user has chosen on the phone for this session. An older service never sends it. */
  inbox: [{ sessionId: string; timeoutMs: number }, { messages: InboxMessage[]; urgent?: string[]; tuning?: TuningOrder }]
  /** How much of its limits the account has used, by the last answer that the session got. `isOld`: that was before now. An older service does not know it. */
  usage: [{ sessionId: string; account?: string; limits: { kind: string; percentUsed: number; resetsAt?: string }[]; isOld?: true }, object]
  /** What the session works with. `done`: the order that it has carried out, `problem`: what of it did not work. An older service does not know it. */
  tuning: [{ sessionId: string; done?: string; problem?: string } & Tuning, object]
  /**
   * Claude's own words for the chat on the phone. They ask nothing and never ring. `isLast`: the end of a turn.
   * `isNote`: not Claude's words but something about the session, shown between the messages. An older service shows it as a message.
   * `isUrgent`: a note that something waits for the user now, so it always makes a sound. `messageId` works like `requestId`.
   */
  message: [{ sessionId: string; cwd: string; text: string; isLast?: boolean; isNote?: boolean; isUrgent?: boolean; messageId?: string }, { messageId: string }]
  /** Files for the chat on the phone. Answered once they are prepared, which takes a minute or more for a video. `isHere`: the user reads there now. */
  files: [{ sessionId: string; cwd: string; files: string[]; text?: string; isHere: boolean }, { messageIds: string[]; refused: RefusedFile[] }]
  /** Loads the plugins of a session anew that the service itself runs. An older service does not know it. */
  reload: [{ sessionId: string }, { isTaken: boolean }]
  /**
   * What the session builds and the user can see live in a call. `simulators`: ids or names, the newest last. `url`: a page that this Mac serves itself,
   * instead of them. An older service does not know it. One that does not know pages finds nothing in the empty list and says `unknown`, which is never said of a page otherwise.
   * `off`: it is noted, but switched off, or nothing answers there. `ambiguous`: several have this name. `refused`: no page or app that may be shown. `macApp`: path, bundle id or name of a Mac app instead; `noPermission`: macOS does not let the service see its window yet. `isPossible`: the phone and this Mac can show it.
   */
  live: [
    { sessionId: string; cwd: string; simulators: string[]; url?: string; macApp?: string; app?: string; isSure: boolean },
    { state: 'ready' | 'off' | 'unknown' | 'ambiguous' | 'noTools' | 'refused' | 'noPermission'; name?: string; isPossible: boolean },
  ]
  /**
   * Moves an iOS Simulator for Claude, or looks at it. `text` and `problem` are for Claude, `image` is a JPEG that the service deletes later,
   * exactly as large as the space of the coordinates. Whether the user allows it is up to this plugin. An older service does not know it.
   */
  simulator: [
    { sessionId: string; cwd: string; action: string; device?: string } & Record<string, unknown>,
    { device?: { udid: string; name: string }; width?: number; height?: number; text?: string; image?: string; problem?: string },
  ]
  /** `delivered: true`: Claude has read it. */
  ack: [{ messageId: string; delivered: boolean; reason?: 'refused' }, object]
}

/** `missing`: no era binary. `down`: the service is not running. `unpaired`: it runs, but there is no phone. */
export type Failure = 'missing' | 'down' | 'unpaired' | 'error'

/** `reason`: why the service refused the command, in its own words. */
export type Reply<T> = { value: T; failure?: undefined; reason?: undefined } | { value?: undefined; failure: Failure; reason?: string }

/** The longest one wait may take: the service allows no more. */
export const WAIT_MS = 540_000

const SERVICE_IS_DOWN = 3

/** `isOld`: it does not know `activity`. Then it does not know a repeated message by its id either. `canSteer`: it knows `simulator`; undefined until it was asked. */
export const service: { isOld: boolean; canSteer?: boolean } = { isOld: false }

export const isUnknownCommand = (reason = '') => /^(Bilinmeyen komut|Unknown command|(Kullanım|Usage): era plugin)/.test(reason)

export const newId = () =>
  globalThis.crypto?.randomUUID?.() ??
  'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () => Math.floor(Math.random() * 16).toString(16))

let binary: string | undefined

async function findBinary($: EngineInterface) {
  if (binary !== undefined) return binary
  const home = await $.env.get('HOME')
  const places = [await $.env.get('ERA_BIN'), `${home}/.era/bin/era`, `${home}/.local/bin/era`, '/opt/homebrew/bin/era']
  for (const place of places) {
    if (place && (await $.fs.exists(place))) return (binary = place)
  }
  return undefined
}

/**
 * Runs a command that takes long. A session without a terminal (the desktop app) keeps every finished
 * turn open for up to a minute while a $.process.run is under way; it does not wait for a spawned child.
 */
export async function runLong($: EngineInterface, argv: string[], input?: string, signal?: AbortSignal) {
  const child = $.process.spawn({ argv, input })
  const end = () => void child.return(undefined as never).catch(() => undefined)
  if (signal?.aborted) end()
  signal?.addEventListener('abort', end, { once: true })
  let stdout = ''
  let stderr = ''
  for (;;) {
    const piece = await child.next()
    if (piece.done) return { exitCode: piece.value?.code ?? 1, stdout, stderr }
    if (piece.value.stream === 'stdout') stdout += piece.value.text
    else stderr += piece.value.text
  }
}

function refusal(stdout: string): string | undefined {
  try {
    const { error } = JSON.parse(stdout)
    return typeof error === 'string' && error ? error : undefined
  } catch {
    return undefined
  }
}

/** Nothing in a hook waits for these, and a slow service must not keep a finished turn open. */
const IN_BACKGROUND = ['activity', 'message', 'ack', 'tuning', 'usage', 'live']
const TIMEOUT_MS = 20_000
/** To boot a simulator or install an app takes long. The service has shorter limits of its own. */
const STEERING_MS = 240_000

/** `runLong` with an end. */
async function runAside($: EngineInterface, argv: string[], input: string, most = TIMEOUT_MS, signal?: AbortSignal) {
  const late = new AbortController()
  const timer = $.clock.after(most, () => late.abort())
  if (signal?.aborted) late.abort()
  signal?.addEventListener('abort', () => late.abort(), { once: true })
  const ran = await runLong($, argv, input, late.signal).finally(() => timer.cancel())
  if (late.signal.aborted) throw new Error('timed out')
  return ran
}

/**
 * Runs `era plugin <command>`. Never throws: a failure must leave Claude Code's own behaviour in place.
 * `signal` ends a command that waits.
 */
export async function era<C extends keyof Commands>(
  $: EngineInterface,
  command: C,
  input: Commands[C][0],
  signal?: AbortSignal,
): Promise<Reply<Commands[C][1]>> {
  const path = await findBinary($)
  if (path === undefined) return { failure: 'missing' }
  const argv = [path, 'plugin', command]
  try {
    // The service prepares the files of a call before it answers.
    const isLong = 'timeoutMs' in input || command === 'files' || ('images' in input && Array.isArray(input.images) && input.images.length > 0)
    const ran = isLong
      ? await runLong($, argv, JSON.stringify(input), signal)
      : IN_BACKGROUND.includes(command) || command === 'simulator'
        ? await runAside($, argv, JSON.stringify(input), command === 'simulator' ? STEERING_MS : TIMEOUT_MS, signal)
        : await $.process.run(argv, { stdin: JSON.stringify(input), timeoutMs: TIMEOUT_MS })
    if (ran.exitCode === 0) return { value: JSON.parse(ran.stdout) }
    if (signal?.aborted) return { failure: 'error' }
    $.ui.log(`era plugin ${command}: exit ${ran.exitCode} ${ran.stderr.slice(0, 200)}`, { to: 'debug' })
    return ran.exitCode === SERVICE_IS_DOWN ? { failure: 'down' } : { failure: 'error', reason: refusal(ran.stdout) }
  } catch (error) {
    // The file may have been replaced or removed by an update: look for it again next time.
    binary = undefined
    $.ui.log(`era plugin ${command}: ${String(error).slice(0, 200)}`, { to: 'debug' })
    return { failure: 'error' }
  }
}

export type Closed =
  | { status: 'decided'; outcome: Outcome }
  /** `unavailable`: the phone never got the request. `lost`: it did, but the service went away meanwhile. */
  | { status: 'expired' | 'cancelled' | 'resolvedLocally' | 'unavailable' | 'lost' }

/** Not $.clock.sleep: its time would count against the hook's own ten seconds. */
export async function rest($: EngineInterface, tries: number) {
  await runLong($, ['/bin/sleep', tries < 30 ? '2' : '15']).catch(() => undefined)
}

/**
 * Takes a request back. Never await it in a hook: once a dispatch is aborted (Esc) its $ calls
 * fail until the hook has returned, so the first try may be lost and a later one gets through.
 * It outlasts an outage: otherwise the phone could still answer a request nobody waits for.
 */
export async function cancelRequest($: EngineInterface, requestId: string, reason: 'resolvedLocally' | 'cancelled', by?: 'chat') {
  let errors = 0
  for (let tries = 0; errors < 15; tries++) {
    const { failure, reason: refusal } = await era($, 'cancel', { requestId, reason, by })
    if (failure === undefined || failure === 'missing' || refusal !== undefined) return
    if (failure !== 'down') errors += 1
    await rest($, tries)
  }
}

/** Nobody knows whether the service got it: it is down, the connection broke, or it was too slow. */
export const isOpen = ({ failure, reason }: Reply<unknown>) => failure === 'down' || (failure !== undefined && failure !== 'unpaired' && reason === undefined && !service.isOld)

/** Repeats a command that the service knows again by its id until it is taken or refused; bridges a restart for about an hour. */
export async function insist<C extends 'message' | 'ack' | 'tuning'>($: EngineInterface, command: C, input: Commands[C][0]) {
  let reply = await era($, command, input)
  for (let tries = 1; isOpen(reply) && tries < 270; tries++) {
    await rest($, tries)
    reply = await era($, command, input)
  }
  return reply
}

/** Puts Claude's answer into the chat on the phone. */
export async function sendMessage($: EngineInterface, message: Commands['message'][0]) {
  await insist($, 'message', { messageId: newId(), ...message })
}

/** Puts files into the chat on the phone. Bridges a restart of the service, for about a minute. */
export async function sendFiles($: EngineInterface, files: Commands['files'][0], most = 30) {
  let reply = await era($, 'files', files)
  for (let tries = 1; reply.failure === 'down' && tries < most; tries++) {
    await rest($, tries)
    reply = await era($, 'files', files)
  }
  return reply
}

/**
 * Waits until a request is closed. A restart of the service is bridged for about a minute,
 * or for as long as it takes when nothing is held up by the waiting.
 */
export async function waitUntilClosed($: EngineInterface, requestId: string, isPatient = false): Promise<Closed> {
  let errors = 0
  for (let tries = 0; errors < 30; tries++) {
    const { value, failure, reason } = await era($, 'wait', { requestId, timeoutMs: WAIT_MS })
    if (value === undefined) {
      // The service answered, and it does not know this request.
      if (failure === 'error' && reason !== undefined) break
      if (!isPatient || failure !== 'down') errors += 1
      await rest($, tries)
      continue
    }
    errors = 0
    tries = 0
    if (value.status !== 'waiting') return value as Closed
  }
  return { status: 'lost' }
}
