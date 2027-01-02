import type { EngineInterface, PluginState, Register, SessionRateLimit, SessionState, ToolCallResult, TurnCompleteInput } from 'claude-code'

import type { Activity } from './activity'
import { Bubbles, StepText } from './bubbles'
import { commandFailed, commandIn, commandOnlyAtMac, commandRan, commandRefused, isOnlyAtMac, isRefused, outputOf, RELOAD, reloadSent } from './commands'
import { CARD_TOOLS, cardDraft, deviceId, offersToKeep, willLook, type Card, type CardStage } from './cards'
import { failedNote, finished, limitEnd, notTaken, refused, stoppedOnMac } from './endings'
import { cancelRequest, era, isOpen, isUnknownCommand, newId, rest, runLong, sendFiles, sendMessage, service, waitUntilClosed, WAIT_MS, type Closed, type Commands, type Draft, type Failure, type InboxMessage, type Outcome, type Reply } from './era'
import { language, languageIn, languageBefore, speak, tx, type Language } from './language'
import { Live } from './live'
import { Prompts } from './prompts'
import { sessionOf, type Session } from './session'
import { seenIn, type Seen } from './showing'
import { ACTIONS, APP_SIMULATOR, canSteer, deviceIn, deviceMeant, forgetYes, grant, granted, isGranted, latestDevice, noteAsked, OUR_SIMULATOR, steer, wasAsked, writtenIn, type Device, type Unclear } from './simulator'
import { carryOut, changeIn, ultracodeIn, type Tuning, type TuningOrder } from './tuning'
import { absolutePaths, AGAIN_SCHEMA, againPrompt, againVerdict, callDraft, isFresh, isPhonePicture, openQuestion, permissionDecision, permissionDraft, refusedNote, sentence, simulatorDraft, stoppedDraft, WAITS_SCHEMA, waitsPrompt, waitsVerdict, windowDraft, type CallInput, type Talk } from './requests'
import {
  answerTo,
  askedAgain,
  asPrompt,
  CALL_USER,
  callResult,
  callTitle,
  FILES_INTERRUPTED,
  FILES_UNKNOWN,
  filesResult,
  filesTitle,
  fromPhone,
  isSaidInCall,
  GO_ON,
  LIMIT_IS_OVER,
  LIVE_UNKNOWN,
  liveResult,
  liveTitle,
  missingImages,
  newLanguage,
  noFilesSent,
  noLive,
  noOtherWay,
  NO_PICTURE,
  notHere,
  notPossible,
  notSteered,
  NOW_ON_PHONE,
  refusedByService,
  rule,
  RULE_OFF,
  ruleForAgents,
  SEND_FILES,
  SHOW_LIVE,
  SIMULATOR,
  simulatorResult,
  simulatorTitle,
  STEERING_AWAY,
  STEERING_UNKNOWN,
  TYPED_INSTEAD,
  ULTRACODE,
  useOurs,
  withoutCard,
  wroteInstead,
  wroteUnclear,
  wroteWhileBusy,
} from './words'
import type { EndedTurn, Unanswered } from '../types'

type Stopped = NonNullable<PluginState['callme']['stopped']>

const IS_ON = { plugin: 'callme', key: 'isOn' } as const
const STOPPED = { plugin: 'callme', key: 'stopped' } as const
const STARTED = { plugin: 'callme', key: 'isStarted' } as const
const ON_PHONE = { plugin: 'callme', key: 'isOnPhone' } as const
const ENDED = { plugin: 'callme', key: 'ended' } as const
const TOLD_LANGUAGE = { plugin: 'callme', key: 'language' } as const

/** Claude goes on by itself again and again, for example with a scheduled prompt: the same question must not ring the phone each time. */
const MOST_TIMES_ASKED = 3

const help = () => tx('Usage: /callme on, /callme off, /callme status or /callme here', 'Kullanım: /callme on, /callme off, /callme durum veya /callme burada')

/** call_user calls that are waiting now. `isPreparing`: the phone does not show it yet. `endHere` ends one with a text for the model, and tells whether it was still open. */
const openCalls = new Map<string, { isMain: boolean; isPreparing?: true; endHere: (result: string, by?: 'chat') => boolean }>()

/** A permission, question or plan dialog that is on the phone too. `end` closes it there: with a decision, or because it was settled here. False: that had happened already. */
type Dialog = {
  agentId?: string
  tool: string
  input: Record<string, unknown>
  simulator?: Device
  requestId?: string
  end: (how: Closed, by?: 'chat') => boolean
}
const openDialogs = new Set<Dialog>()

/** `isTold`: the phone knows about it. */
type OpenWindow = { requestId?: string; isTold?: true }
/** A window here that only the Mac can answer. It is put on the phone once it has been open for a moment. */
let openWindow: OpenWindow | undefined
/** Allowed on the phone at `at`, and not started since. After a moment that means: Claude Code or the app wants the answer here all the same. `isTold`: the phone knows. */
let answered: (Card & { agentId?: string; at: number; isTold?: true })[] = []
let dialogsEndedAt = 0
/** Calls whose yes from the phone had no effect. Asking for it again would be a promise that cannot be kept. */
const onlyHere = new Set<string>()
/** What the phone was asked about a card of this call. `isOver`: the card is gone. */
type Ring = { card: Card; device?: Device; requestId?: string; isOver?: true }
/** A tool call from its beginning, also while it waits for a permission. `leave` ends it with a text for Claude; what runs beneath is stopped. */
type ToolCall = Pick<Card, 'tool' | 'input'> & { id: string; isMain: boolean; agentId?: string; ring?: Ring; leave: (words: string) => void }
const toolCalls = new Map<string, ToolCall>()
/** Calls that hold a card open while they run, as far as the phone has been told. */
const openCards = new Set<ToolCall>()
/** A dialog's request on the phone. Those about one simulator share it: `waiting` counts them. */
type Ask = { requestId?: string; isOver?: true; waiting: number; isAnswered?: true; endedHere?: { by?: 'chat' } }
const simulatorAsks = new Map<string, Ask>()
/** Calls of our simulator tool that a person was asked about. When one begins, they have said yes. */
const askedCalls = new Set<string>()
/** What the app's simulator tool has worked for, as the calls name it. No card can be open for these. */
const worksInApp = new Set<string>()
const namedInApp = (input: Record<string, unknown>) => JSON.stringify([input.udid, input.device])
/** A call of the app's simulator tool that takes longer than this probably waits for a card. */
const STUCK_MS = 25_000
const STUCK_STARTING_MS = 70_000
/** The form or sign-in of an MCP server that is open now. */
let openForm: { server: string; message: string } | undefined
const WINDOW_GRACE_MS = 2_000
/** A command that ends the conversation or the calls lifts a stop too, and has to come before what the stop held back. */
const COMMAND_MS = 400

let isBound = false
/** A person sits at a terminal; false in the desktop app. */
let isTerminal = false
let isTurnRunning = false
/** The turn that runs or ran last in the main conversation. */
let turnId: string | undefined
/** This copy of the plugin saw a turn begin or go on. Before that, only the kept state knows about one. */
let hasSeenTurn = false
/** The turn this plugin ended itself, so that a message is read at once. */
let ownAbort: string | undefined
/** Counts turns and local prompts, so that a late verdict about an older turn is dropped. */
let turnCount = 0
/** A call of this turn expired without an answer. */
let wasUnanswered = false
/** The question a turn ended with, until the person answers it or writes something else. */
let unanswered: Unanswered | undefined
/** What Claude writes in this turn, cut into bubbles, and the ones that wait for the phone. */
let writing = new Bubbles()
let written: string[] = []
/** What the user wrote or said last, wherever they did. */
let lastSaid = ''
/** The last call about a question of this conversation that the user answered by voice. */
let lastTalk: Talk | undefined
/** The end of the last answer, held back because it asks something: its question brings it along a moment later. */
let held = ''
/** Nothing of this turn's text passed by as it was written. */
let isUnseen = true
/** The same as the state `isOnPhone`, at hand while text streams. */
let isPhoneHere = false
/** The user typed on the Mac while a turn of the phone runs: that one still answers there, the next one does not. */
let isLeaving = false
/** Claude knows that its words are read on the phone. */
let isToldAboutPhone = false
/** Messages leave one after the other, in the order they were written. */
let outbox: Promise<void> = Promise.resolve()
type Message = Pick<Commands['message'][0], 'text' | 'isLast' | 'isNote' | 'isUrgent' | 'messageId'>

/** What this plugin does beside the hooks. `messages` are texts for the phone, `isNote` one about the session. */
let session: (Session & {
  report: (activity: Activity) => Promise<boolean>
  send: (messages: Message[]) => void
  takeBack: (requestId: string, reason?: 'resolvedLocally' | 'cancelled', by?: 'chat') => void
  ringAboutCard: (call: ToolCall, card: Card, stage: CardStage) => void
  listen: () => void
  lookAtWindow: () => void
  lookAtBackground: () => void
  takeUpTurn: () => void
}) | undefined
let sessionState: SessionState['status'] = 'idle'
/** What a window on the Mac waits for, once it has been open for a moment. */
let macWaits: 'permission' | 'window' | undefined
/** How the API ended the last turn. */
let failure: { kind: string; until?: number } | undefined
let limit: { until?: number; since: number; isOwed?: boolean } | undefined
/** Words from the phone have entered, and Claude has not written a word since. */
let isUnanswered = false
let wasStopped = false
let isRetrying = false
/** Messages that the user wants to be read now. */
const hurried = new Set<string>()
let isHurrying = false
let saidUnreachable = false
let isPhonePaired: boolean | undefined
/** The one that the rules named which Claude has read. */
let toldLanguage: Language | undefined
/** What Claude works with, and what the service was told of it last. */
let tuning: Tuning = {}
let toldTuning = ''
let toldUsage = { limits: '', at: 0 }
/** Choices from the phone are carried out one after the other, and what is told goes in line too: the newest has to arrive last. */
let tunings: Promise<void> = Promise.resolve()
let telling: Promise<unknown> = Promise.resolve()
/** The service hands a choice out again when it is not sure that it arrived. */
const orders = new Map<string, { isDone: boolean; problem?: string }>()
/** Ends the loop that reads the phone's messages for this session. */
let listening: { sessionId: string; loop: AbortController } | undefined
/** What Claude can use while calls are on; undefined while they are off. */
let tools: { dispose: () => Promise<void> }[] | undefined

const live = new Live(async activity => session?.report(activity) ?? false, () => outbox, Date.now, doing => {
  const activity = doing.now()
  if (!service.isOld) return activity
  return { phase: ['idle', 'limited', 'stopped', 'background'].includes(activity.phase) ? 'idle' : 'working', since: 0 }
})

const prompts = new Prompts({
  isBusy: () => isTurnRunning,
  // The minute is for clocks that differ from those of the API.
  isLimited: () => limit?.until !== undefined && Date.now() < limit.until + 60_000,
  wasStopped: () => wasStopped,
  isRefusing: showRefusal,
  lost: prompt => {
    // A chat message says so itself on the phone.
    if (prompt.isOwn && !prompt.isFromPlugin) session?.send([{ text: notTaken(), isNote: true }])
  },
})

/** The answers go where the user last wrote or decided. */
async function setOnPhone($: EngineInterface, isHere: boolean) {
  isLeaving = false
  if (!isHere) isToldAboutPhone = false
  if (isPhoneHere === isHere) return
  isPhoneHere = isHere
  await $.state.set(ON_PHONE, isHere, { lasts: 'transcript' })
}
const nowOnPhone = ($: EngineInterface) => setOnPhone($, true)

/** Sends what is complete. Without the phone it is kept, in case the user turns up there before the next step. */
function sendWritten($: EngineInterface, more: string[], isEnd = false) {
  written.push(...more.filter(Boolean))
  if (!isPhoneHere || tools === undefined || written.length === 0) return
  const texts = written
  written = []
  session?.send(texts.map((text, i) => ({ text, isLast: isEnd && i === texts.length - 1 })))
}

function send($: EngineInterface, messages: Message[]) {
  const named = messages.map(message => ({ messageId: newId(), ...message }))
  const last = named.findLast(message => !message.isNote)
  if (last) live.said(last.messageId)
  // Asked now: after a /resume the process goes on with another session, while these may still wait for the service.
  const from = Promise.all([$.session.id(), $.session.cwd()]).catch(() => undefined)
  outbox = outbox.then(async () => {
    const [sessionId, cwd] = (await from) ?? []
    if (sessionId === undefined || cwd === undefined) return
    for (const message of named) await sendMessage($, { sessionId, cwd, ...message })
  }).catch(() => undefined)
}

/** The question did not go to the phone, so its text comes as an ordinary message. */
function releaseHeld($: EngineInterface) {
  const text = held
  held = ''
  if (text) sendWritten($, [text], true)
}

const isOn = async ($: EngineInterface) => (await $.state.get(IS_ON)).value === true

const setup = (failure: Failure) =>
  ({
    missing: tx('The era command wasn\'t found.', 'era komutu bulunamadı.'),
    down: tx('The Messengera service isn\'t running. To start it, run this in Terminal: era install', 'Messengera servisi çalışmıyor. Başlatmak için terminalde: era install'),
    unpaired: tx('No iPhone is paired. To pair yours, run this in Terminal: era pair', 'Eşleştirilmiş bir telefon yok. Eşleştirmek için terminalde: era pair'),
    error: tx('The Messengera service reported an error. To find out more, run this in Terminal: era doctor', 'Messengera servisi hata verdi. Kontrol için terminalde: era doctor'),
  })[failure]

function sayUnreachable($: EngineInterface, failure: Failure) {
  if (saidUnreachable) return
  saidUnreachable = true
  $.ui.log(`${setup(failure)} ${tx('Your phone won\'t ring until the service is back. Claude Code works as usual.', 'Servis dönene kadar telefonun çalmayacak, Claude Code her zamanki gibi çalışır.')}`)
}

async function announce($: EngineInterface, state: { enabled: boolean; online: boolean; endReason?: 'closed'; isHere?: boolean }, sessionId?: string) {
  const working = service.isOld ? { working: isTurnRunning } : {}
  const account = state.online ? await $.env.get('CLAUDE_CODE_USER_EMAIL') : undefined
  const reply = await era($, 'session', { sessionId: sessionId ?? (await $.session.id()), cwd: await $.session.cwd(), ...working, ...state, ...(account && { account }) })
  if (reply.value) {
    isPhonePaired = reply.value.phonePaired
    const before = language()
    speak(languageIn(reply.value.language))
    if (language() !== before && tools !== undefined && state.online) showStatus($)
  }
  return reply
}

/** Claude reads the rules now, in the language of this moment. */
async function noteLanguage($: EngineInterface) {
  toldLanguage = language()
  await $.state.set(TOLD_LANGUAGE, toldLanguage, { lasts: 'transcript' })
}

/** For Claude, when the phone has changed its language since. */
async function changedLanguage($: EngineInterface) {
  if (tools === undefined || toldLanguage === undefined || toldLanguage === language()) return []
  await noteLanguage($)
  return [newLanguage()]
}

/** Sixteen seconds: launchd starts a crashed service again after ten. */
const RESTART_TRIES = 8

/** Nobody has to be told: `/callme on` has done that. The phone may have been paired since. */
async function hasNoPhone($: EngineInterface) {
  if (isPhonePaired === false) await announce($, { enabled: true, online: true })
  return isPhonePaired === false
}

/** `isSettled`: nobody needs the request any more. `signal` also ends the preparing of its files. */
async function createRequest($: EngineInterface, draft: Draft, isSettled = () => false, signal?: AbortSignal): Promise<Reply<{ requestId: string }>> {
  if (await hasNoPhone($)) return { failure: 'unpaired' }
  const requestId = newId()
  const input = { sessionId: await $.session.id(), cwd: await $.session.cwd(), requestId, ...draft }
  let reply = await era($, 'request', input, signal)
  // The service may be starting again, for example after an update. Once it is known to be away, nobody waits for it.
  for (let tries = 0; isOpen(reply) && reply.failure !== 'missing' && !saidUnreachable && tries < RESTART_TRIES && !isSettled(); tries++) {
    await rest($, tries)
    if (!isSettled()) reply = await era($, 'request', input, signal)
  }
  // Too slow is not refused: it may ring all the same, and nobody would wait for the answer.
  if (reply.failure === 'error' && isOpen(reply)) session?.takeBack(requestId)
  if (reply.value) saidUnreachable = false
  else if (reply.reason) $.ui.log(`${tx('This question couldn\'t be sent to your phone', 'Bu soru telefonuna gönderilemedi')}: ${reply.reason}`)
  else if (!isSettled()) sayUnreachable($, reply.failure)
  return reply
}

const whenAborted = (signal: AbortSignal) =>
  new Promise<'aborted'>(resolve => {
    if (signal.aborted) resolve('aborted')
    else signal.addEventListener('abort', () => resolve('aborted'), { once: true })
  })

// ---- On and off

function showStatus($: EngineInterface) {
  // The desktop app shows no notice on a tool call, and there a typed message reaches nobody before the turn is over.
  const isWaiting = !isTerminal && [...openCalls.values()].some(call => call.isMain)
  $.ui.status(
    isWaiting
      ? tx('waiting for an answer from your phone; to answer here, stop Claude first, then type', 'telefonundan cevap bekleniyor; buradan cevaplamak için önce durdur, sonra yaz')
      : tx('calls on', 'aramalar açık'),
  )
}

async function start($: EngineInterface) {
  const isNew = tools === undefined
  tools ??= await Promise.all([$.tool.register({ ...CALL_USER, title: callTitle() }), $.tool.register({ ...SEND_FILES, title: filesTitle() }), $.tool.register({ ...SHOW_LIVE, title: liveTitle() }), $.tool.register({ ...SIMULATOR, title: simulatorTitle() })])
  showStatus($)
  if (isNew) {
    isPhoneHere = (await $.state.get(ON_PHONE)).value === true
    // Before version 0.12 the rules knew only Turkish.
    toldLanguage = (await $.state.get(TOLD_LANGUAGE)).value ?? 'tr'
  }
  service.isOld = false
  const reply = await announce($, { enabled: true, online: true })
  if (isNew && session) {
    // What this copy has seen before calls were switched on goes before what the last one kept.
    if (Object.keys(tuning).length === 0) tuning = (await session.tuning().catch(() => undefined)) ?? {}
    toldTuning = ''
    learnTuning({ model: await session.model().catch(() => tuning.model) })
    tellTuning()
    void $.session.usage().then(({ rateLimits }) => tellUsage($, rateLimits, true)).catch(() => undefined)
    await restoreLimit()
    await prompts.restore(session)
    lookForOrphans()
    live.reporter.start(session.after)
  }
  session?.listen()
  return reply
}

function stopListening() {
  listening?.loop.abort()
  listening = undefined
}

async function stop($: EngineInterface) {
  stopListening()
  live.reporter.stop()
  limit = undefined
  live.tasks.clear()
  live.doing.end('limited', 'stopped', 'background')
  askedCalls.clear()
  worksInApp.clear()
  openWindow = undefined
  answered = []
  unanswered = undefined
  lastTalk = undefined
  held = ''
  // Nothing that is still being found out about the old conversation may reach the new one.
  turnCount += 1
  $.ui.status(undefined)
  await Promise.all((tools ?? []).map(tool => tool.dispose()))
  tools = undefined
}

async function turnOn($: EngineInterface) {
  await $.state.set(IS_ON, true, { lasts: 'transcript' })
  const { value, failure } = await start($)
  // Said here already, so the listener does not repeat it.
  saidUnreachable = failure !== undefined
  await noteLanguage($)
  const missing = failure ?? (value?.phonePaired ? undefined : 'unpaired')
  const problem = missing && `${tx('But it can\'t ring right now', 'Ama şu an arayamaz')}: ${setup(missing)}`
  return [tx('Calls are on. Your iPhone rings when Claude needs you.', 'Aramalar açık. Claude sana ihtiyaç duyduğunda iPhone\'un çalacak.'), problem].filter(Boolean).join('\n')
}

/** The user began this conversation just now: no scheduled run, no `claude -p` of a program, and nobody has switched calls on or off in it. */
async function isNewHere($: EngineInterface, text: string) {
  if ((await $.state.get(IS_ON)).value !== undefined || text.startsWith('<scheduled-task')) return false
  if (await $.env.get('CLAUDE_CODE_CHILD_SESSION')) return false
  const isInApp = (await $.env.get('CLAUDE_CODE_ENTRYPOINT')) === 'claude-desktop' && (await $.env.get('CLAUDE_CODE_SESSION_ATTENDED')) === '1'
  return (isTerminal || isInApp) && (await $.session.messages()).length === 0
}

/** The user can have new conversations come to the phone without `/callme on`. True: this one does from now on. */
async function turnOnByItself($: EngineInterface, text: string) {
  if (tools !== undefined || !(await isNewHere($, text))) return false
  if (!(await era($, 'starts', {})).value?.isAutomatic) return false
  await turnOn($)
  return true
}

async function turnOff($: EngineInterface) {
  // Before the service hears of it: that moment it tells the phone that the waiting messages have failed.
  stopListening()
  await prompts.giveUp()
  await $.state.set(IS_ON, false, { lasts: 'transcript' })
  await $.state.set(STOPPED, null)
  await $.state.set(ENDED, null)
  await forgetYes($)
  await session?.keepLimit(null)
  await setOnPhone($, false)
  await stop($)
  await era($, 'cancel', { sessionId: await $.session.id(), reason: 'cancelled' })
  await announce($, { enabled: false, online: true })
}

async function describeState($: EngineInterface) {
  const enabled = await isOn($)
  const { value, failure } = await announce($, { enabled, online: true })
  return [
    tx(`Calls are ${enabled ? 'on' : 'off'} in this session.`, `Bu oturumda aramalar ${enabled ? 'açık' : 'kapalı'}.`),
    failure ? setup(failure) : tx('The Messengera service is running.', 'Messengera servisi çalışıyor.'),
    value && (value.phonePaired ? tx('An iPhone is paired.', 'Telefon eşleştirilmiş.') : setup('unpaired')),
    help(),
  ]
    .filter(Boolean)
    .join('\n')
}

// ---- What can be seen live in a call

/** Told last. */
let liveNote = { of: '', at: 0 }

async function noteLive($: EngineInterface, sessionId: string, cwd: string, seen: Seen) {
  const of = JSON.stringify([sessionId, seen])
  if (liveNote.of === of && Date.now() - liveNote.at < 60_000) return
  liveNote = { of, at: Date.now() }
  await era($, 'live', { sessionId, cwd, ...seen })
}

// ---- Files for the phone

type HandedOver = { sessionId: string; cwd: string; files: string[]; text?: string }

/** Behind what Claude wrote before, but later messages do not wait for the conversion. */
async function bringFiles($: EngineInterface, handed: HandedOver) {
  await outbox
  if (tools === undefined || (await hasNoPhone($))) return
  const { value, failure, reason } = await sendFiles($, { ...handed, isHere: isPhoneHere })
  if (failure && !reason) return $.ui.log(`${tx('The file couldn\'t be sent to your phone.', 'Dosya telefonuna gönderilemedi.')} ${setup(failure)}`)
  const why = isUnknownCommand(reason)
    ? tx('The Messengera service on your Mac is out of date and needs an update first.', 'Mac\'teki Messengera servisi eski, önce güncellenmesi gerekiyor.')
    : sentence(reason ?? '')
  const note = value ? refusedNote(value.refused) : `${tx('The file couldn\'t be sent.', 'Dosya gönderilemedi.')} ${why}`
  if (!note) return
  if (!isPhoneHere) return $.ui.log(note)
  const { sessionId, cwd } = handed
  outbox = outbox.then(() => sendMessage($, { sessionId, cwd, text: note, isNote: true })).catch(() => undefined)
}

/** Waits for the messages on their way, for ten seconds at most. Only a $ call that is under way does not count against the hook's time. */
async function outboxSent($: EngineInterface) {
  let isSent = false
  void outbox.then(() => (isSent = true))
  await Promise.resolve()
  for (let tries = 0; !isSent && tries < 50; tries++) await runLong($, ['/bin/sleep', '0.2']).catch(() => undefined)
}

// ---- The model, how hard it works, and Ultracode

function learnTuning(more: Tuning) {
  const { model, effort, ultracode } = { ...tuning, ...more }
  if (model === tuning.model && effort === tuning.effort && ultracode === tuning.ultracode) return
  tuning = { model, effort, ultracode }
  void session?.keepTuning(tuning)
  tellTuning()
}

/** With an order it always tells: the phone waits for that. */
function tellTuning(done?: string, problem?: string) {
  const now = JSON.stringify(tuning)
  // A choice is confirmed also when calls were switched off meanwhile.
  if (!session || (done === undefined && (tools === undefined || now === toldTuning || now === '{}'))) return
  toldTuning = now
  const at = session, state = tuning
  telling = telling.then(async () => {
    const { failure } = await at.tellTuning(state, done, problem)
    if (failure && toldTuning === now) toldTuning = ''
  }).catch(() => undefined)
}

async function takeTuning(order: TuningOrder) {
  const at = session
  if (!at) return
  const known = orders.get(order.id)
  if (known?.isDone) tellTuning(order.id, known.problem)
  if (known) return
  orders.set(order.id, { isDone: false })
  const work = tunings.then(() => new Promise<void>(done => {
    // Inside a hook Claude Code refuses it. While Claude works it waits by itself.
    at.after(0, () => {
      void carryOut(order, async (command, args) => (await at.run({ command, args })).text, at.model, at.sleep)
        .then(async ({ changed, problem }) => {
          learnTuning({ ...changed, model: await at.model().catch(() => tuning.model) })
          orders.set(order.id, { isDone: true, problem })
          tellTuning(order.id, problem)
        })
        .catch(() => undefined)
        .then(done)
    })
  }))
  tunings = work
  if (!isTurnRunning) await Promise.race([work, new Promise<void>(done => at.after(10_000, done))])
}

/** Somebody has typed `/model` or `/effort`. */
async function learnFrom(command: string, args: string | undefined, text: string | undefined) {
  const change = changeIn(command, args, text)
  const at = session
  if (!change || !at) return
  const read = () => at.model().catch(() => tuning.model)
  let model = await read()
  // The session names it a moment later.
  for (let tries = 0; command === 'model' && model === tuning.model && tries < 10; tries++) {
    await at.sleep(100)
    model = await read()
  }
  learnTuning({ ...change, model })
}

// ---- The limits of the account

async function tellUsage($: EngineInterface, limits: SessionRateLimit[], isOld?: true) {
  const now = JSON.stringify(limits)
  // Again after a while, so that the phone knows how old it is.
  if (tools === undefined || limits.length === 0 || (now === toldUsage.limits && Date.now() - toldUsage.at < 60_000)) return
  toldUsage = { limits: now, at: Date.now() }
  const account = await $.env.get('CLAUDE_CODE_USER_EMAIL')
  await era($, 'usage', { sessionId: await $.session.id(), ...(account && { account }), limits: limits.map(({ kind, percentUsed, resetsAt }) => ({ kind, percentUsed, ...(resetsAt && { resetsAt }) })), ...(isOld && { isOld }) })
}

// ---- Messages from the phone

async function listen($: EngineInterface) {
  const sessionId = await $.session.id()
  // A second reader would take messages away from the first one.
  if (listening?.sessionId === sessionId) return
  stopListening()
  const loop = new AbortController()
  listening = { sessionId, loop }
  const { signal } = loop
  let pause = 2_000
  const rests = async () => {
    await $.clock.sleep(pause)
    pause = Math.min(pause * 2, 60_000)
  }
  try {
    while (!signal.aborted) {
      const { value } = await era($, 'inbox', { sessionId, timeoutMs: WAIT_MS }, signal)
      if (signal.aborted) return
      if (value === undefined) {
        // A restarted service has to learn again that this session is here and what it does, before the next long wait.
        do {
          await rests()
          if (signal.aborted) return
          service.isOld = false
          service.canSteer = undefined
        } while ((await announce($, { enabled: true, online: true }, sessionId)).failure !== undefined)
        saidUnreachable = false
        live.reporter.again()
        // It may be a newer one, which wants to know this too.
        toldTuning = ''
        tellTuning()
        continue
      }
      try {
        let isNew = false
        // The messages that came with it shall be answered that way already.
        if (value.tuning) await takeTuning(value.tuning)
        for (const message of value.messages) isNew = (await receive($, message, signal)) || isNew
        readNow(value.urgent)
        pause = 2_000
        // Messages stay in the inbox until they are read: do not spin on them.
        if (!isNew && value.messages.length > 0) await $.clock.sleep(2_000)
      } catch (error) {
        $.ui.log(`inbox: ${String(error).slice(0, 200)}`, { to: 'debug' })
        await rests()
      }
    }
  } finally {
    if (listening?.loop === loop) listening = undefined
  }
}

/** Tells whether there was anything new to do. */
async function receive($: EngineInterface, message: InboxMessage, signal: AbortSignal) {
  if (commands.has(message.id)) return false
  const known = await prompts.known(message.id)
  if (known.isOnItsWay) return false
  if (known.delivered !== undefined) {
    // Still in the inbox although it was settled: the acknowledgement got lost.
    void session?.acknowledge(message.id, known.delivered)
    return false
  }
  const open = (await $.state.get(STOPPED)).value
  const question = open?.question
  // Claude never wrote a question that a small model worded, and the process that asked may have ended since: the answer has to bring it along.
  const isToGuessed = (open?.unanswered?.isGuessed === true || open?.isCut === true) && message.requestId === open.requestId
  const said = isToGuessed ? answerTo(question, message.text) : message.text
  // Right after a turn its question is not on the phone yet: a "yes" from there means something else.
  const isUnseenYet = held !== '' || Boolean((await $.state.get(ENDED)).value)
  // Said in a call that was about no request. A question on the phone would have come up there first, so the user has not heard this one.
  const isSaid = message.requestId === undefined && isSaidInCall(message.text)
  if (isSaid) lastTalk = { told: '', asked: '', said: message.text, at: Date.now() }
  const isAside = isTurnRunning || isUnseenYet || (isSaid && question !== undefined)
  const prompt = {
    id: message.id,
    now: isAside ? wroteWhileBusy(said) : said,
    later: isAside || question === undefined ? wroteWhileBusy(said) : isToGuessed ? said : answerTo(question, message.text),
    at: message.at ?? known.at ?? Date.now(),
  }

  // Switched off or in another conversation by now: it was not meant for that one.
  if (signal.aborted) return false
  // The phone ties whatever is written to a question that is open. A command answers none, and leaves it open.
  if (await takeCommand($, message)) return true
  await nowOnPhone($)
  // The last copy of an older question may still be open while Claude works.
  const isStoppedOpen = Boolean(open)
  // The session is blocked in a call or a dialog and could not read the message otherwise.
  const calls = [...openCalls.values()].filter(call => call.isMain)
  // Several dialogs can share one request.
  const dialogs = [...openDialogs].filter((dialog, i, all) => dialog.agentId === undefined && (dialog.requestId === undefined || all.findIndex(d => d.requestId === dialog.requestId) === i))
  const cards = [...toolCalls.values()].filter(c => c.ring?.requestId !== undefined)
  const mainCards = cards.filter(c => c.isMain)
  // The message answers what it names, or the only thing that waits.
  const isOnlyOne = message.requestId === undefined && !isSaid && !isStoppedOpen && calls.length + dialogs.length + mainCards.length === 1
  const dialog = [...openDialogs].find(d => d.requestId !== undefined && d.requestId === message.requestId) ?? (isOnlyOne ? dialogs[0] : undefined)
  const call = openCalls.get(message.requestId ?? '') ?? (isOnlyOne ? calls[0] : undefined)
  const card = cards.find(c => c.ring?.requestId === message.requestId) ?? (isOnlyOne ? mainCards[0] : undefined)
  const outcome = { verdict: 'instruct', text: message.text, spoken: false } as const
  const isTaken = dialog
    ? [...openDialogs].filter(d => d === dialog || (d.requestId !== undefined && d.requestId === dialog.requestId)).map(d => d.end({ status: 'decided', outcome }, 'chat')).includes(true)
    : card
      ? leaveCard(card, outcome, 'chat')
      : call
        ? call.endHere(wroteInstead(message.text), 'chat')
        : !isSaid && calls.map(c => c.endHere(wroteUnclear(message.text), 'chat')).includes(true)
  if (isTaken) {
    const agentId = dialog ? dialog.agentId : card?.agentId
    if (!agentId) lastSaid = message.text
    await prompts.addToTool({ ...prompt, agentId })
    return true
  }

  // Words that answer nothing leave the open question alone: it goes with the new turn and comes back after it.
  if (!isSaid) {
    unanswered = undefined
    await dropStopped($, 'resolvedLocally', 'chat')
  }
  if (signal.aborted) return false
  await prompts.add({ ...prompt, ...(isSaid && !message.isNow && { isAlone: true as const }) })
  return true
}

/** Slash commands from the phone that wait or run. */
const commands = new Set<string>()

/** Runs what the user wrote as a command, once Claude rests. False: it is an ordinary message, such as one that begins with a path. */
async function takeCommand($: EngineInterface, { id, text }: InboxMessage) {
  const asked = commandIn(text)
  if (!asked || !session) return false
  const at = session
  const isNo = isRefused(asked.name)
  const name = isNo ? asked.name : (await at.commands().catch(() => [])).find(known => known.toLowerCase() === asked.name.toLowerCase())
  if (name === undefined) return false
  commands.add(id)
  await nowOnPhone($)
  if (isNo) {
    void at.acknowledge(id, false)
    at.send([{ text: commandRefused(name), isNote: true }])
    return true
  }
  await at.keepCommand({ id, name })
  // Inside a hook Claude Code refuses it.
  at.after(0, () => void runCommand(at, id, name, asked.args))
  return true
}

const RELOAD_MS = 6_000

async function runCommand(at: NonNullable<typeof session>, id: string, name: string, args: string) {
  // Asked of the service it would not wait by itself, and Claude may be on the phone right now.
  if (name === RELOAD && isTurnRunning) return void at.after(1_000, () => void runCommand(at, id, name, args))
  const turns = turnCount
  if (name === RELOAD && (await at.reload().catch(() => false))) {
    // The new copy of this plugin tells that it is there, see `endCommand`.
    at.after(RELOAD_MS, () => {
      void at.acknowledge(id, true)
      at.send([{ text: reloadSent(), isNote: true }])
      void at.keepCommand(null)
    })
    return
  }
  try {
    const { text } = await at.run({ command: name, args })
    void learnFrom(name, args, text)
    const isRefusedThere = isOnlyAtMac(text)
    void at.acknowledge(id, !isRefusedThere)
    const output = isRefusedThere ? { text: commandOnlyAtMac(name), isNote: true as const } : outputOf(text)
    if (output) at.send([output])
    else
      // One that is a prompt for Claude gets its answer.
      at.after(1_500, () => {
        if (turns === turnCount && !isTurnRunning) at.send([{ text: commandRan(name), isNote: true }])
      })
  } catch (error) {
    void at.acknowledge(id, false)
    at.send([{ text: commandFailed(name, error), isNote: true }])
  }
  void at.keepCommand(null)
}

/** The command ended the copy of this plugin that had started it. */
async function endCommand(at: Session & { send: (messages: Message[]) => void }) {
  const left = await at.command()
  if (!left) return
  await at.keepCommand(null)
  commands.add(left.id)
  void at.acknowledge(left.id, true)
  at.send([{ text: commandRan(left.name), isNote: true }])
}

/** "Hemen okusun": ends the turn. The messages that wait enter by themselves then, all in order. The service says it once, so it is kept in mind. */
function readNow(ids: readonly string[] = []) {
  ids.forEach(id => hurried.add(id))
  for (const id of hurried) if (!prompts.progress(id)) hurried.delete(id)
  if (hurried.size === 0) return
  // Nothing is given up for a summary half made or a question that is on the phone.
  const isBlocked = live.doing.has('compacting') || live.doing.has('waitingForYou')
  if (isTurnRunning && turnId !== undefined && ownAbort !== turnId && !isBlocked && [...hurried].some(id => prompts.progress(id) === 'queued')) {
    ownAbort = turnId
    // Rejected: the turn has just ended by itself.
    session?.abort(turnId).catch(() => (ownAbort = undefined))
  }
  if (isHurrying) return
  isHurrying = true
  session?.after(500, () => {
    isHurrying = false
    readNow()
  })
}

/** The person stopped Claude at the Mac. Claude Code does not tell what ends that in every case, so it is tried now and then. */
function showRefusal(isRefusing: boolean) {
  if (!isRefusing) return live.doing.end('stopped')
  live.doing.begin('stopped')
  if (isRetrying) return
  isRetrying = true
  session?.after(60_000, () => {
    isRetrying = false
    if (live.doing.has('stopped')) prompts.flush()
  })
}

// ---- What the session does, for the phone

/** Tells whether the service knows it now. */
async function report($: EngineInterface, activity: Activity): Promise<boolean> {
  if (activity.phase === 'background') void lookAtBackground($)
  if (!service.isOld) {
    const { value, reason } = await era($, 'activity', { sessionId: await $.session.id(), cwd: await $.session.cwd(), ...activity })
    if (value) return true
    service.isOld = isUnknownCommand(reason)
    if (reason === undefined || tools === undefined) return false
    // The service forgot the session, or it is too old for more than "a turn runs".
  }
  const { value } = await announce($, { enabled: true, online: true })
  return service.isOld && value !== undefined
}

/** Calls and dialogs on the phone, and windows that only the Mac can answer. */
function showWaiting() {
  // Beside an agent in the background Claude itself goes on.
  const isBlocking = (isMain: boolean) => isMain || !live.isInStep
  const isAsking = [...openCalls.values()].some(call => !call.isPreparing && isBlocking(call.isMain)) || [...openDialogs].some(dialog => isBlocking(dialog.agentId === undefined))
  if (isAsking) live.doing.begin('waitingForYou')
  else live.doing.end('waitingForYou')
  // Right after an answer from the phone the session still says that it waits, until the call has begun.
  const left = macWaits && !openWindow?.isTold ? dialogsEndedAt + WINDOW_GRACE_MS - Date.now() : 0
  if (left > 0) session?.after(left, showWaiting)
  const cause = [...openCards].some(card => isBlocking(card.isMain)) ? 'permission' : left > 0 ? undefined : macWaits
  if (cause && openDialogs.size === 0) live.doing.begin('waitingAtMac', { cause })
  else live.doing.end('waitingAtMac')
}

const runningAgents = async ($: EngineInterface) => (await $.agent.list().catch(() => [])).filter(agent => agent.status === 'running' || agent.status === 'waiting')

/** The end of a command starts a turn. An agent can also end without one. */
async function lookAtBackground($: EngineInterface) {
  const running = await runningAgents($)
  if (isTurnRunning) return
  live.tasks.helpers(running)
  if (live.tasks.isEmpty) live.doing.end('background')
}

/** After a reload in the middle of a turn. */
async function takeUpTurn($: EngineInterface) {
  const value = await session?.turn()
  if (hasSeenTurn) return
  if (value) {
    isTurnRunning = true
    turnId = value
    live.turnStarted()
  } else {
    const running = await runningAgents($)
    if (isTurnRunning) return
    live.tasks.helpers(running)
    if (!live.tasks.isEmpty) live.doing.begin('background')
  }
}

/** Idle for a while, so whatever this plugin still believes to run is over. */
function settleIdle() {
  session?.after(1_000, () => {
    if (sessionState !== 'idle') return
    isTurnRunning = false
    if (!live.tasks.isEmpty) session?.lookAtBackground()
    if (live.doing.has('working')) void live.turnEnded(held !== '', () => !isTurnRunning)
  })
  lookForOrphans()
}

/** By then a session that works has said so, also after a reload. */
function lookForOrphans() {
  session?.after(5_000, () => {
    if (sessionState === 'idle' && !isTurnRunning) void prompts.findOrphans().catch(() => undefined)
  })
}

// ---- Usage limits

/** The words of the error name the end of the limit. If not, the last figures of the API may. */
async function endOfLimit($: EngineInterface, words: string) {
  const said = limitEnd(words)
  if (said !== undefined) return said
  const { rateLimits } = await $.session.usage()
  const ends = rateLimits.filter(l => l.percentUsed >= 100 && l.resetsAt).map(l => Date.parse(l.resetsAt!))
  return ends.length > 0 ? Math.max(...ends) : undefined
}

function beginLimit(until: number | undefined) {
  limit = { since: Date.now(), ...(until !== undefined && until > Date.now() && { until }), isOwed: isUnanswered || limit?.isOwed }
  live.doing.begin('limited', { until: limit.until }, limit.since)
  void session?.keepLimit(limit.until === undefined ? null : { ...limit, until: limit.until })
  watchLimit()
}

async function restoreLimit() {
  const value = await session?.limit()
  if (!value || limit) return
  limit = value
  live.doing.begin('limited', { until: value.until }, value.since)
  watchLimit()
}

/** Looks once a minute: a timer does not count while the Mac sleeps. */
function watchLimit() {
  const watched = limit
  if (watched?.until === undefined) return
  const look = () => {
    if (limit !== watched) return
    const left = watched.until! + 60_000 - Date.now()
    if (left > 0) return void session?.after(Math.min(left, 60_000), look)
    endLimit()
    // The user was told that Claude reads their words now. Those that wait bring the earlier ones back to mind.
    if (watched.isOwed && prompts.isEmpty) void prompts.add({ id: `limit:${watched.until}`, now: LIMIT_IS_OVER, later: LIMIT_IS_OVER, at: Date.now(), isOwn: true, isFromPlugin: true })
  }
  look()
}

function endLimit() {
  if (!limit) return
  const wasKept = limit.until !== undefined
  limit = undefined
  live.doing.end('limited')
  if (!wasKept) return
  void session?.keepLimit(null)
  prompts.flush()
}

/** Claude writes: whatever limit there was has ended. */
function heardFromClaude() {
  isUnanswered = false
  if (limit) endLimit()
}

// ---- Turns that end with a question or an error

/** Asks a model whether a turn without a plain question waits for the user all the same. */
async function guessQuestion($: EngineInterface, answer: string) {
  if (!answer.trim()) return undefined
  try {
    const reply = await $.model.complete({ model: 'sonnet', prompt: waitsPrompt(answer, lastSaid), schema: WAITS_SCHEMA, maxTokens: 300, timeoutMs: 15_000 })
    return reply.isAnswered ? waitsVerdict(reply.text) : undefined
  } catch {
    return undefined
  }
}

/** Whether a question would only go on with a call that has just ended. Then it waits in the chat. */
async function repeatsTalk($: EngineInterface, question: string, answer: string, isGuessed: boolean) {
  const talk = lastTalk
  if (!isFresh(talk, Date.now())) return false
  // Claude asked nothing, and the user was there a moment ago.
  if (isGuessed) return true
  try {
    const reply = await $.model.complete({ model: 'sonnet', prompt: againPrompt(question, answer, talk), schema: AGAIN_SCHEMA, maxTokens: 100, timeoutMs: 10_000 })
    return reply.isAnswered && againVerdict(reply.text)
  } catch {
    return false
  }
}

async function afterTurn($: EngineInterface, ended: EndedTurn) {
  const { turn, answer, isAsked } = ended
  // The session may go on, or be switched off, while the model decides.
  const isStill = async () => turn === turnCount && !isTurnRunning && (await isOn($))
  // The service has all bubbles now, so a reload must not send the last one again.
  await outbox
  await keepEnded($, turn, { ...ended, last: undefined })

  const plain = isAsked ? undefined : openQuestion(answer)
  // The last copy of the older question stays on the phone; the model must not start it all over.
  const mayGuess = !isAsked && plain === undefined && !isLastCopy(unanswered) && (await isStill())
  const question = plain ?? (mayGuess ? await guessQuestion($, answer) : undefined)
  const isGuessed = question !== undefined && plain === undefined
  if (question !== undefined && (await isStill())) {
    // Claude went on by itself and is stuck on the same matter: another round for the old question, not a new one.
    const isSame = unanswered !== undefined && (isGuessed || unanswered.draft.prompt === question)
    if (!isSame || !isLastCopy(unanswered)) {
      const isQuiet = await repeatsTalk($, question, answer, isGuessed)
      if (await isStill()) {
        const draft = { ...stoppedDraft(answer, question, ended.held), ...(isQuiet && { quiet: true as const }) }
        unanswered = { draft, timesAsked: (isSame && unanswered?.timesAsked) || 0, ...(isGuessed && { isGuessed }) }
        if (await tellAboutStop($, unanswered.draft, unanswered)) held = ''
      }
    }
  }
  if (turn === turnCount) releaseHeld($)
  if (!isTurnRunning) live.stopWriting()
  await keepEnded($, turn, null)
  // Without a new question the one of an earlier turn is still open, if only Claude itself went on since.
  if (isAsked || question !== undefined || !unanswered || isLastCopy(unanswered) || !(await isStill())) return
  // Newer messages may stand between: the question comes with everything it is about.
  await tellAboutStop($, { ...unanswered.draft, newDetail: undefined }, unanswered)
}

/** Every turn of the phone ends with something to see there: an answer, a question or this line. `hasEnd`: its last words are on their way. */
function sayHowItEnded(e: TurnCompleteInput, isOwnAbort: boolean, hasEnd: boolean) {
  const turn = turnCount
  // Behind what Claude still wrote. When another turn runs by then, or another conversation goes on, there is nothing to tell.
  session?.after(1_500, () => {
    if (isTurnRunning || turn !== turnCount) return
    const line = {
      answer: hasEnd || e.answer.trim() || !live.tasks.isEmpty ? undefined : finished(),
      aborted: isOwnAbort ? undefined : stoppedOnMac(),
      refusal: refused(),
      error: failedNote(failure?.kind ?? 'unknown', failure?.until),
    }[e.reason]
    if (line) session?.send([{ text: line, isNote: true }])
  })
}

/** Changes what is kept about a turn, unless a newer one has ended since. */
async function keepEnded($: EngineInterface, turn: number, ended: EndedTurn | null) {
  const { value, version } = await $.state.get(ENDED)
  if (value?.turn === turn) await $.state.set(ENDED, ended, { ifVersion: version })
}

const isLastCopy = (asked?: Unanswered) => asked?.timesAsked === MOST_TIMES_ASKED

/** An answer by button or in writing is no call: nobody has talked about anything. */
function noteTalk(draft: Pick<Draft, 'summary' | 'prompt'>, outcome: Outcome) {
  if (outcome.spoken) lastTalk = { told: draft.summary ?? '', asked: draft.prompt ?? '', said: outcome.text || outcome.choiceLabel || outcome.verdict, at: Date.now() }
}

/** Tells whether the phone has the question now. */
async function tellAboutStop($: EngineInterface, draft: Draft, asked: Unanswered): Promise<boolean> {
  const requestId = (await createRequest($, { ...draft, outlives: true }, () => isTurnRunning || asked !== unanswered)).value?.requestId
  if (requestId === undefined) return false
  // The session went on while the request was made: this copy was never really asked, so it does not count.
  if (!(await isOn($)) || isTurnRunning || asked !== unanswered) {
    void cancelRequest($, requestId, 'resolvedLocally')
    return false
  }
  asked = unanswered = { ...asked, timesAsked: asked.timesAsked + 1 }
  await dropStopped($, 'cancelled')
  const stopped = { requestId, question: asked.draft.prompt, unanswered: asked }
  await $.state.set(STOPPED, stopped)
  void followStopped($, stopped)
  return true
}

async function followStopped($: EngineInterface, { requestId, question, unanswered: asked, isCut }: Stopped) {
  const closed = await waitUntilClosed($, requestId, true)
  if (!(await takeStopped($, requestId))) return
  // The service closes this request while it creates one for a newer question: that one stays.
  if (!asked || unanswered === asked) unanswered = undefined
  if (closed.status === 'lost') void cancelRequest($, requestId, 'cancelled')
  if (closed.status !== 'decided') return
  noteTalk(asked?.draft ?? { prompt: question }, closed.outcome)
  // The last copy stays open while Claude goes on, so a newer question may have come up since.
  const now = asPrompt(closed.outcome, question, isLastCopy(asked) || asked?.isGuessed || isCut)
  const later = asPrompt(closed.outcome, question, true)
  if (!now || !later) return
  await nowOnPhone($)
  await prompts.add({ id: `answer:${requestId}`, now, later, at: Date.now(), isAlone: true, isOwn: true })
}

/**
 * The question that was open when this copy of the plugin began. In a new process nothing of a call lives on,
 * so its answer comes as a message, like that to a finished turn.
 */
async function questionFromBefore($: EngineInterface, isNewProcess: boolean): Promise<Stopped | undefined> {
  const { value: stopped } = await $.state.get(STOPPED)
  // A copy older than 0.13 has not noted that the process began.
  if (stopped || !isNewProcess) return stopped ?? undefined
  const { requestId, question, wasCut } = (await era($, 'takeup', { sessionId: await $.session.id() })).value ?? {}
  if (wasCut) void prompts.add({ id: `cut:${Date.now()}`, now: GO_ON, later: GO_ON, at: Date.now(), isOwn: true, isFromPlugin: true })
  if (requestId === undefined) return undefined
  const before = { requestId, question, isCut: true as const }
  await $.state.set(STOPPED, before)
  return before
}

/** Claims the stopped request, so that only one of answer, local prompt and reloaded copy handles it. */
async function takeStopped($: EngineInterface, requestId?: string) {
  const { value, version } = await $.state.get(STOPPED)
  if (!value || (requestId !== undefined && value.requestId !== requestId)) return undefined
  const { isSet } = await $.state.set(STOPPED, null, { ifVersion: version })
  return isSet ? value.requestId : undefined
}

async function dropStopped($: EngineInterface, reason: 'resolvedLocally' | 'cancelled' = 'resolvedLocally', by?: 'chat') {
  const requestId = await takeStopped($)
  if (requestId !== undefined) void cancelRequest($, requestId, reason, by)
}

// ---- Dialogs

/** Closes dialogs of one conversation (main without an agent id) on the phone, because they were settled here. */
function endDialogs(agentId: string | undefined, isMeant: (dialog: Dialog) => boolean = () => true) {
  for (const dialog of openDialogs) if (dialog.agentId === agentId && isMeant(dialog)) dialog.end({ status: 'resolvedLocally' })
}

/** In a terminal the dialog of a subagent opens only once its request on the phone is closed. */
function openAgentDialogsHere() {
  const waiting = [...openDialogs].filter(dialog => dialog.agentId !== undefined)
  waiting.forEach(dialog => dialog.end({ status: 'resolvedLocally' }))
  return waiting.length
}

// ---- Windows that only the Mac can answer

function watchWindow() {
  if (openWindow) return
  openWindow = {}
  lookAtWindow(WINDOW_GRACE_MS)
}

const lookAtWindow = (ms: number) => void session?.after(ms, () => session?.lookAtWindow())

async function tellAboutWindow($: EngineInterface) {
  const watched = openWindow
  if (!watched || !(await isOn($)) || openWindow !== watched) return
  // Whatever else is open: each call that was allowed and has not begun has a card here. Several can wait side by side.
  for (const card of answered) {
    if (card.isTold || Date.now() < card.at + WINDOW_GRACE_MS) continue
    card.isTold = watched.isTold = true
    if (isOfServer(card.tool)) onlyHere.add(callKey(card))
    const isIt = (call: ToolCall) => !call.ring && call.agentId === card.agentId && callKey(call) === callKey(card)
    // A hook of somebody else can have changed the arguments in between.
    const isLike = (call: ToolCall) => !call.ring && call.agentId === card.agentId && call.tool === card.tool
    const call = [...toolCalls.values()].find(isIt) ?? [...toolCalls.values()].find(isLike)
    if (call) session?.ringAboutCard(call, card, 'allowed')
  }
  const left = dialogsEndedAt + WINDOW_GRACE_MS - Date.now()
  if (left > 0) return lookAtWindow(left)
  // A dialog that is on the phone has a request of its own. When the last one ends, this is called again:
  // another window may have been open beside it, or come right after it.
  if (watched.isTold || openDialogs.size > 0) return
  watched.isTold = true
  const draft = windowDraft(openForm)
  const requestId = (await createRequest($, draft, () => openWindow !== watched)).value?.requestId
  if (requestId === undefined) return
  if (openWindow !== watched) return void cancelRequest($, requestId, 'resolvedLocally')
  watched.requestId = requestId
  const closed = await waitUntilClosed($, requestId, true)
  if (closed.status === 'lost') void cancelRequest($, requestId, 'cancelled')
  // Whatever the user said beyond "I'll have a look" reaches Claude once the window is closed.
  if (closed.status !== 'decided' || closed.outcome.verdict !== 'instruct' || !closed.outcome.text?.trim()) return
  await nowOnPhone($)
  // The turn is still running: by its end these words could pass for the answer to something else.
  const words = wroteWhileBusy(answerTo(draft.prompt, closed.outcome.text))
  await prompts.add({ id: `window:${requestId}`, now: words, later: words, at: Date.now(), isOwn: true })
}

const isOfServer = (tool: string) => tool.startsWith('mcp__')
/** `tool.run` has these beside the arguments of the tool. */
const ENVELOPE = ['tool', 'tool_use_id', 'agentId', 'requestMeta']
/** The same for a call when it asks and when it begins. */
const callKey = ({ tool, input }: Pick<Card, 'tool' | 'input'>) =>
  JSON.stringify([tool, tool === 'Bash' ? input.command : Object.entries(input).filter(([key]) => !ENVELOPE.includes(key)).sort(([a], [b]) => (a < b ? -1 : 1))])

const argumentsOf = (e: object): Record<string, unknown> => Object.fromEntries(Object.entries(e).filter(([key]) => !ENVELOPE.includes(key)))

/** The types lose `e` in a hook with this much in it. */
const agentOf = (e: object) => (e as { agentId?: string }).agentId

function noteTask(call: ToolCall, answer: ToolCallResult): ToolCallResult {
  live.tasks.called(call.tool, call.input, answer.result)
  return answer
}

/** People know a simulator by its name, not by its number. */
async function withDeviceName($: EngineInterface, card: Card): Promise<Card> {
  const id = deviceId(card.input)
  const plist = id && `${await $.env.get('HOME')}/Library/Developer/CoreSimulator/Devices/${id.toUpperCase()}/device.plist`
  const found = plist ? await $.process.run(['/usr/bin/plutil', '-extract', 'name', 'raw', plist], { timeoutMs: 1_000 }).catch(() => undefined) : undefined
  return found?.exitCode === 0 ? { ...card, input: { ...card.input, device: found.stdout.trim() } } : card
}

/** The phone cannot settle the card, but the user can say there that Claude shall go on without it. */
async function ringAboutCard($: EngineInterface, call: ToolCall, card: Card, stage: CardStage) {
  if (call.ring) return
  const ring: Ring = (call.ring = { card })
  if (card.tool === APP_SIMULATOR) {
    ring.device = await deviceOfApp($, card.input)
    // They have said yes to it on the phone: ours can do it.
    if (ring.device && (await isGranted($, ring.device)) && (await canSteer($))) return ring.isOver ? undefined : call.leave(useOurs(ring.device))
    if (ring.device) await noteAsked($, ring.device)
  }
  const draft = cardDraft(await withDeviceName($, card), stage, isTerminal)
  const requestId = (await createRequest($, draft, () => ring.isOver === true)).value?.requestId
  if (requestId === undefined) return
  if (ring.isOver) return void cancelRequest($, requestId, 'resolvedLocally')
  ring.requestId = requestId
  const closed = await waitUntilClosed($, requestId, true)
  if (closed.status === 'lost') void cancelRequest($, requestId, 'cancelled')
  if (ring.isOver) return
  ring.requestId = undefined
  if (closed.status !== 'decided') return
  await nowOnPhone($)
  const { outcome } = closed
  if (!willLook(outcome)) return void leaveCard(call, outcome)
  // Whatever they said beside "I'll look" reaches Claude after the card.
  if (!outcome.text?.trim()) return
  const words = wroteWhileBusy(answerTo(draft.prompt, outcome.text))
  await prompts.add({ id: `card:${requestId}`, now: words, later: words, at: Date.now(), isOwn: true })
}

/** Claude goes on without the card. Tells whether the call still waited for it. */
function leaveCard(call: ToolCall, outcome: Outcome, by?: 'chat') {
  const { ring } = call
  const words = ring && withoutCard(call.tool, outcome, call.tool === APP_SIMULATOR ? (ring.device?.name ?? '?') : undefined)
  if (words === undefined) return false
  endRing(call, by)
  call.leave(words)
  return true
}

/** The card is gone: answered at the Mac, or given up. */
function endRing(call: ToolCall | undefined, by?: 'chat') {
  const ring = call?.ring
  if (!call || !ring) return
  ring.isOver = true
  call.ring = undefined
  if (ring.requestId !== undefined) session?.takeBack(ring.requestId, 'resolvedLocally', by)
}

/** Runs a tool that may open a card of its own meanwhile, and rings when it takes longer than `ms`. */
async function besideCard<T>(id: string, card: Card, stage: CardStage, ms: number, run: () => Promise<T>): Promise<T> {
  const call = toolCalls.get(id)
  const timer = call && session?.after(ms, () => {
    if (tools === undefined) return
    openCards.add(call)
    session?.ringAboutCard(call, card, stage)
    showWaiting()
  })
  try {
    return await run()
  } finally {
    timer?.cancel()
    if (call) openCards.delete(call)
    endRing(call)
    showWaiting()
  }
}

// ---- Simulators

/** The one that a call of the app's tool means. Undefined: it is not plain. */
async function deviceOfApp($: EngineInterface, input: Record<string, unknown>) {
  const meant = await deviceMeant($, input, await latestDevice($))
  return 'problem' in meant ? undefined : meant
}

/** The simulator that a permission is about, when a yes on the phone can be of use for it. */
async function simulatorAskedFor($: EngineInterface, tool: string, input: Record<string, unknown>): Promise<Device | Unclear | undefined> {
  if (tool === OUR_SIMULATOR) return deviceIn(input) ?? { problem: STEERING_AWAY }
  // To close the app's panel moves nothing.
  if (tool !== APP_SIMULATOR || input.action === 'detach' || !(await canSteer($))) return undefined
  const meant = await deviceMeant($, input, await latestDevice($))
  return 'problem' in meant && meant.isBlind ? undefined : meant
}

const askedAs = (input: Record<string, unknown>, agentId = '') => `${agentId} ${callKey({ tool: OUR_SIMULATOR, input })}`

/** Waits until another dialog has put the same question on the phone. */
async function requestOf($: EngineInterface, ask: Ask, isSettled: () => boolean) {
  while (ask.requestId === undefined && !ask.isOver && !isSettled()) await runLong($, ['/bin/sleep', '0.3']).catch(() => undefined)
  return ask.requestId
}

/**
 * Learns from a call of the app's tool whether its card was refused. How the app says so is not known, so until the tool has worked once,
 * every failure counts as a no. At worst the user is asked for ours where their mode would not have asked.
 */
async function learnFromApp($: EngineInterface, input: Record<string, unknown>, ran: ToolCallResult) {
  const named = namedInApp(input)
  // To close the app's panel needs no card, so it tells nothing.
  if (input.action === 'detach' || worksInApp.has(named)) return
  if (ran.isError !== true && ran.deny === undefined) return void worksInApp.add(named)
  const device = await deviceOfApp($, input)
  if (device) await noteAsked($, device)
}

function closeWindow($: EngineInterface) {
  const requestId = openWindow?.requestId
  openWindow = undefined
  answered = []
  if (requestId !== undefined) void cancelRequest($, requestId, 'resolvedLocally')
}

// ---- Hooks

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    isBound = true
    isTerminal = e.isInteractive
    session = {
      ...sessionOf($),
      report: activity => report($, activity),
      send: messages => send($, messages),
      takeBack: (requestId, reason = 'cancelled', by) => void cancelRequest($, requestId, reason, by),
      ringAboutCard: (call, card, stage) => void ringAboutCard($, call, card, stage).catch(() => undefined),
      listen: () => void listen($).catch(() => undefined),
      lookAtWindow: () => void tellAboutWindow($).catch(() => undefined),
      lookAtBackground: () => void lookAtBackground($),
      takeUpTurn: () => void takeUpTurn($).catch(() => undefined),
    }
    const { after, keepTasks } = session
    live.bind(after, tasks => void keepTasks(tasks).catch(() => undefined))
    speak(await languageBefore($, (await $.state.get(TOLD_LANGUAGE)).value))
    await $.command.register({
      name: 'callme',
      description: tx('Let Claude call your iPhone when it needs you', 'Claude sana ihtiyaç duyduğunda iPhone\'unu arasın'),
      argumentHint: tx('[on|off|status|here]', '[on|off|durum|burada]'),
      immediate: true,
    })
    const isNewProcess = !(await $.state.get(STARTED)).value
    if (isNewProcess) await $.state.set(STARTED, true)
    if (await isOn($)) {
      live.tasks.restore(await session.tasks().catch(() => []))
      // For a command alone the session counts as idle, so no state of it says that something goes on.
      if (!live.tasks.isEmpty && !(await session.turn().catch(() => undefined)) && !isTurnRunning) live.doing.begin('background')
      await start($)
      void endCommand(session).catch(() => undefined)
      const stopped = await questionFromBefore($, isNewProcess)
      if (stopped) {
        unanswered = stopped.unanswered
        void followStopped($, stopped)
      }
      const { value: ended } = await $.state.get(ENDED)
      if (ended) {
        const again = { ...ended, turn: turnCount }
        await $.state.set(ENDED, again)
        held = ended.held ?? ''
        if (ended.last && isPhoneHere) session.send([{ ...(typeof ended.last === 'string' ? { text: ended.last } : ended.last), isLast: true }])
        void afterTurn($, again)
      }
    }
    return next(e)
  })

  // A /resume inside the running process brings the switch back without a session.start.
  on('state.set', { plugin: 'callme', key: 'isOn' }, async ($, e, next) => {
    const set = await next(e)
    if (isBound && next.origin.plugin === 'engine') {
      if (e.value === true) await start($)
      else await Promise.all([stop($), prompts.clear()])
    }
    return set
  })

  // The order in which the engine brings the values back is its own.
  on('state.set', { plugin: 'callme', key: 'isOnPhone' }, async ($, e, next) => {
    if (next.origin.plugin === 'engine') isPhoneHere = e.value === true
    return next(e)
  })

  on('session.end', async ($, e, next) => {
    const wasOn = tools !== undefined
    stopListening()
    live.reporter.stop()
    // There is time for one command only. The service takes the open requests back with it; an older one has to be told.
    if (wasOn || e.reason === 'unload') {
      const goodbye = announce($, { enabled: e.reason !== 'unload', online: false, endReason: 'closed' }, e.sessionId)
      await Promise.all([goodbye, service.isOld && era($, 'cancel', { sessionId: e.sessionId, reason: 'cancelled' })])
    }
    // After /clear and /resume the process goes on with another conversation.
    if (e.reason === 'clear' || e.reason === 'resume') await Promise.all([stop($), prompts.clear(), forgetYes($)])
    return next(e)
  })

  on('session.compact', async ($, e, next) => {
    // Ahead of time nothing is held up yet.
    if (e.agentId !== undefined || e.trigger === 'precompute') return next(e)
    live.doing.begin('compacting')
    try {
      return await next(e)
    } finally {
      live.doing.end('compacting')
    }
  })

  on('command.run', { command: 'callme' }, async ($, e) => {
    switch (e.args.trim().toLocaleLowerCase('tr')) {
      case 'on':
      case 'aç':
        return { text: await turnOn($), context: [rule()] }
      case 'off':
      case 'kapat': {
        const wasOn = await isOn($)
        await turnOff($)
        return { text: tx('Calls are off.', 'Aramalar kapalı.'), ...(wasOn && { context: [RULE_OFF] }) }
      }
      case 'burada':
      case 'here':
        return {
          text: openAgentDialogsHere() > 0
            ? tx('The subagent\'s permission dialog is opening here.', 'Alt ajanın izin penceresi burada açılıyor.')
            : tx('No subagent is waiting for a permission on your phone.', 'Telefonunda bekleyen bir alt ajan izni yok.'),
          isTextDisplayOnly: true,
        }
      case '':
      case 'durum':
      case 'status':
        return { text: await describeState($), isTextDisplayOnly: true }
      default:
        return { text: help(), isTextDisplayOnly: true }
    }
  })

  on('command.run', { command: /^(model|effort)$/ }, async ($, e, next) => {
    const ran = await next(e)
    void learnFrom(e.command, e.args, ran.text)
    return ran
  })

  on('session.measure', async ($, e, next) => {
    void tellUsage($, e.rateLimits).catch(() => undefined)
    return next(e)
  })

  on('prompt.attachment', async ($, e, next) => {
    const isUltracode = e.agentId === undefined ? ultracodeIn(e.type) : undefined
    if (isUltracode !== undefined) learnTuning({ ultracode: isUltracode })
    return next(e)
  })

  on('classic.SessionStart', { source: 'compact' }, async ($, e, next) => {
    const beneath = await next(e)
    if (!(await isOn($))) return beneath
    isToldAboutPhone = false
    await noteLanguage($)
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), rule()] }
  })

  on('classic.SubagentStart', async ($, e, next) => {
    const beneath = await next(e)
    if (!(await isOn($))) return beneath
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), ruleForAgents()] }
  })

  // Answered at tool.call, ahead of the permission check: calling the user must not need the user's permission.
  // Listens, and ends a call that a card at the Mac holds up once the user wants that.
  on('tool.call', async ($, e, next) => {
    const isMain = e.agentId === undefined
    let leave: ToolCall['leave'] = () => undefined
    const left = new Promise<ToolCallResult>(resolve => (leave = deny => resolve({ deny })))
    const call: ToolCall = { id: e.tool_use_id, tool: e.tool, input: argumentsOf(e), isMain, agentId: e.agentId, leave }
    if (tools !== undefined) toolCalls.set(call.id, call)
    if (isMain) live.callBegan(call.id, call.tool)
    else live.tasks.does(e.agentId!, call.tool, call.input)
    try {
      return await Promise.race([next(e), left]).then(isMain ? answer => noteTask(call, answer) : undefined)
    } finally {
      endRing(call)
      toolCalls.delete(call.id)
      if (isMain) live.callEnded(call.id, call.tool)
    }
  })

  on('tool.call', { tool: 'mcp__callme__call_user' }, async ($, e, next) => {
    const draft = callDraft(e as unknown as CallInput, await $.session.cwd())
    if (!draft.summary || !draft.prompt) return { deny: 'summary and question are needed. The user was not called.' }
    const missing: string[] = []
    for (const image of draft.images ?? []) if (!(await $.fs.exists(image))) missing.push(image)
    if (missing.length > 0) return { deny: missingImages(missing) }

    const isMain = e.agentId === undefined
    let isEnded = false
    let endedBy: 'chat' | undefined
    let endHere: (text: string, by?: 'chat') => boolean = () => false
    const endedHere = new Promise<string>(end => {
      endHere = (text, by) => {
        if (isEnded) return false
        isEnded = true
        endedBy = by
        end(text)
        return true
      }
    })
    const stopped = Promise.race([endedHere, whenAborted(next.signal)])
    const resultOf = (ended: string) => ({ result: ended === 'aborted' ? callResult({ status: 'cancelled' }) : ended })
    const takeBack = (requestId: string, ended: string) => void cancelRequest($, requestId, ended === 'aborted' ? 'cancelled' : 'resolvedLocally', endedBy)

    // A film takes the service a minute. Whoever types or writes meanwhile must not be called afterwards.
    let key: string = e.tool_use_id
    openCalls.set(key, { isMain, isPreparing: true, endHere })
    try {
      const making = new AbortController()
      const creating = createRequest($, { ...draft, ...(isMain && { outlives: true as const }) }, () => making.signal.aborted, making.signal)
      const made = await Promise.race([creating, stopped])
      if (typeof made === 'string') {
        making.abort()
        void creating.then(({ value }) => value && takeBack(value.requestId, made)).catch(() => undefined)
        return resultOf(made)
      }
      if (made.value === undefined) return made.reason ? { deny: refusedByService(made.reason) } : { result: callResult({ status: 'unavailable' }) }
      const { requestId } = made.value
      openCalls.delete(key)
      openCalls.set((key = requestId), { isMain, endHere })
      if (isMain) {
        unanswered = undefined
        // Not awaited: after an Esc it fails, and the call below still has to be taken back.
        void dropStopped($, 'cancelled').catch(() => undefined)
      }
      showWaiting()
      if (isTerminal) {
        $.ui.notice(e.tool_use_id, isMain
          ? tx('Waiting for an answer from your phone. You can also answer by typing here.', 'Telefonundan cevap bekleniyor. Buradan yazarak da cevaplayabilirsin.')
          : tx('Waiting for an answer from your phone.', 'Telefonundan cevap bekleniyor.'))
      } else showStatus($)
      const ended = await Promise.race([waitUntilClosed($, requestId), stopped])
      isEnded = true
      if (typeof ended !== 'string') {
        if (isMain && ended.status === 'expired') wasUnanswered = true
        if (ended.status === 'lost') void cancelRequest($, requestId, 'cancelled')
        if (ended.status === 'decided') {
          if (isMain) {
            lastSaid = ended.outcome.text ?? ''
            noteTalk(draft, ended.outcome)
          }
          await nowOnPhone($)
        }
        return { result: callResult(ended) }
      }
      takeBack(requestId, ended)
      return resultOf(ended)
    } finally {
      openCalls.delete(key)
      showWaiting()
      if (isTerminal) $.ui.notice(e.tool_use_id, undefined)
      else if (tools) showStatus($)
    }
  }).catch(($, e, next) => ({ result: callResult({ status: 'unavailable' }) }))

  // Answered here for the same reason.
  on('tool.call', { tool: 'mcp__callme__send_files' }, async ($, e, next) => {
    const { files: given, text } = e as unknown as { files?: string[]; text?: string }
    if (!Array.isArray(given) || given.length === 0) return { deny: 'files is needed: the paths of the files. Nothing was sent.' }
    const cwd = await $.session.cwd()
    const files = absolutePaths(given, cwd)
    const send = async () => {
      await outboxSent($)
      if (await hasNoPhone($)) return undefined
      return sendFiles($, { sessionId: await $.session.id(), cwd, files, text, isHere: isPhoneHere }, RESTART_TRIES)
    }
    const sent = await Promise.race([send(), whenAborted(next.signal)])
    if (sent === 'aborted') return { result: FILES_INTERRUPTED }
    return sent?.value ? { result: filesResult(files, sent.value.refused) } : { deny: isUnknownCommand(sent?.reason) ? FILES_UNKNOWN : noFilesSent(sent?.reason) }
  }).catch(() => ({ deny: noFilesSent() }))

  on('tool.call', { tool: 'mcp__callme__show_live' }, async ($, e, next) => {
    const given = e as unknown as { simulator?: string; url?: string; mac_app?: string; app?: string }
    const simulator = given.simulator?.trim()
    const url = given.url?.trim()
    const macApp = given.mac_app?.trim()
    const wanted = simulator || url || macApp
    if (!wanted || [simulator, url, macApp].filter(Boolean).length > 1)
      return { deny: 'Give one of these: simulator, its UDID or its name; url, the address of a page of this Mac; or mac_app, the path of a Mac app that you build.' }
    const what = simulator ? { simulators: [simulator], ...(given.app && { app: given.app }) } : { simulators: [], ...(url ? { url } : { macApp }) }
    const { value, reason } = await era($, 'live', { sessionId: await $.session.id(), cwd: await $.session.cwd(), ...what, isSure: true })
    return value ? { result: liveResult(wanted, value, simulator ? 'simulator' : url ? 'page' : 'app') } : { deny: isUnknownCommand(reason) ? LIVE_UNKNOWN : noLive(reason) }
  }).catch(() => ({ deny: noLive() }))

  // From here on the call names the simulator, so that everybody is asked about the one that is moved.
  on('tool.call', { tool: OUR_SIMULATOR }, async ($, e, next) => {
    const input = argumentsOf(e)
    if (!ACTIONS.some(action => action === input.action)) return { deny: notPossible(input.action) }
    const isPossible = await canSteer($)
    if (!isPossible) return { deny: isPossible === undefined ? STEERING_AWAY : STEERING_UNKNOWN }
    if (input.action === 'list') return next(e)
    const device = await deviceMeant($, input, await latestDevice($))
    if ('problem' in device) return { deny: device.problem }
    const named = { ...(e as object), ...writtenIn(device) }
    const asked = askedAs(argumentsOf(named), agentOf(e))
    const call = toolCalls.get((e as { tool_use_id: string }).tool_use_id)
    if (call) call.input = argumentsOf(named)
    try {
      return await next(named as never)
    } finally {
      // Refused at the Mac: that it was asked about must not count as a yes for a later call. The same call can wait a second time beside this one.
      if (![...toolCalls.values()].some(other => other !== call && other.tool === OUR_SIMULATOR && askedAs(other.input, other.agentId) === asked)) askedCalls.delete(asked)
    }
  }).catch(($, e, next) => (next.called ? next(e) : { deny: STEERING_AWAY }))

  // A yes of the user lets it run in every mode, and so does nothing else once they were asked: neither a mode nor a rule.
  on('tool.check', { tool: OUR_SIMULATOR }, async ($, e, next) => {
    const beneath = await next(e)
    if (beneath.decision === 'deny') return beneath
    const input = (e.input ?? {}) as Record<string, unknown>
    // The names of the simulators only.
    if (input.action === 'list') return { decision: 'allow' }
    const device = deviceIn(input)
    if (!device) return { decision: 'ask' }
    if (await isGranted($, device)) return { decision: 'allow' }
    return (await wasAsked($, device)) ? { decision: 'ask', reason: askedAgain(device.name) } : beneath
  }).catch(() => ({ decision: 'ask' }))

  on('classic.PermissionRequest', async ($, e, next) => {
    const beneath = await next(e)
    if (beneath.decision !== undefined || !(await isOn($))) return beneath
    const input = (e.tool_input ?? {}) as Record<string, unknown>
    if (isPhonePicture(e.tool_name, input, await $.env.get('HOME'))) return { ...beneath, decision: { behavior: 'allow' } }
    const card: Card = { tool: e.tool_name, input, isKept: offersToKeep(e.tool_name, e.permission_suggestions) }
    const isOurs = e.tool_name === OUR_SIMULATOR
    const meant = await simulatorAskedFor($, e.tool_name, input)
    // Nobody can say yes or no to a simulator that has no name yet, and Claude can give it at once.
    if (meant && 'problem' in meant) return { ...beneath, decision: { behavior: 'deny', message: meant.problem } }
    const simulator = meant
    const sessionId = await $.session.id()
    const allowed = (device: Device, outcome?: Outcome) => (isOurs ? { behavior: 'allow' as const } : { behavior: 'deny' as const, message: useOurs(device, outcome) })
    const asked = isOurs ? askedAs(input, e.agent_id) : undefined
    if (simulator) {
      await noteAsked($, simulator)
      if (await isGranted($, simulator)) return { ...beneath, decision: allowed(simulator) }
      if (asked) askedCalls.add(asked)
    }
    // The last time the yes from the phone had no effect.
    const isKnown = !simulator && onlyHere.has(callKey(card))
    if (isKnown) {
      openWindow ??= {}
      openWindow.isTold = true
    }
    // An answer in the dialog does not abort this hook: the hooks below tell of it, maybe before the request exists.
    let isEndedHere = false
    let endedBy: 'chat' | undefined
    let end: Dialog['end'] = () => false
    const ended = new Promise<Closed>(resolve => {
      end = (how, by) => {
        if (isEndedHere) return false
        isEndedHere = true
        endedBy = by
        resolve(how)
        return true
      }
    })
    const dialog: Dialog = { agentId: e.agent_id, tool: e.tool_name, input, simulator, end }
    openDialogs.add(dialog)
    showWaiting()
    const before = simulator && simulatorAsks.get(simulator.id)
    const ask: Ask = before ?? { waiting: 0 }
    ask.waiting += 1
    if (simulator) simulatorAsks.set(simulator.id, ask)
    try {
      const draft = isKnown ? cardDraft(await withDeviceName($, card), 'known', isTerminal) : simulator ? simulatorDraft(simulator.name) : permissionDraft(e.tool_name, input)
      const shared = before && (await requestOf($, before, () => isEndedHere))
      const requestId = shared ?? (await createRequest($, draft, () => isEndedHere)).value?.requestId
      if (requestId === undefined) return beneath
      ask.requestId = requestId
      dialog.requestId = requestId
      if (isTerminal && e.agent_id !== undefined) {
        $.ui.log(tx('A subagent needs a permission, and the question is on your phone. To answer it here: /callme here', 'Bir alt ajan izin istiyor, soru telefonunda. Buradan cevaplamak için: /callme burada'))
      }
      const closed = await Promise.race([waitUntilClosed($, requestId), ended, whenAborted(next.signal)])
      const wasEndedHere = isEndedHere
      isEndedHere = true
      if (wasEndedHere || closed === 'aborted' || closed.status === 'lost') ask.endedHere = { by: endedBy }
      if (closed === 'aborted' || closed.status !== 'decided') return beneath
      if (!wasEndedHere) ask.isAnswered = true
      if (!wasEndedHere || endedBy) await nowOnPhone($)
      if (isKnown) {
        const message = withoutCard(e.tool_name, closed.outcome)
        return message === undefined ? beneath : { ...beneath, decision: { behavior: 'deny', message } }
      }
      const decision = permissionDecision(e.tool_name, input, closed.outcome)
      if (!decision) return beneath
      if (simulator && decision.behavior === 'allow') {
        // Another session by now, or calls are off: nobody has said yes to that.
        if (!(await grant($, simulator, sessionId))) return beneath
        return { ...beneath, decision: allowed(simulator, closed.outcome) }
      }
      if (simulator && decision.behavior === 'deny') {
        if (asked) askedCalls.delete(asked)
        return { ...beneath, decision: { behavior: 'deny', message: `${decision.message}\n${noOtherWay(simulator.name)}` } }
      }
      // A no always counts.
      if (decision.behavior === 'allow' && (card.tool === 'Bash' || isOfServer(card.tool))) answered.push({ ...card, agentId: e.agent_id, at: Date.now() })
      return { ...beneath, decision }
    } finally {
      ask.isOver = true
      ask.waiting -= 1
      // Another dialog may still wait for the same answer.
      if (ask.waiting === 0 && ask.endedHere && !ask.isAnswered && ask.requestId !== undefined) void cancelRequest($, ask.requestId, 'resolvedLocally', ask.endedHere.by)
      if (simulator && simulatorAsks.get(simulator.id) === ask) simulatorAsks.delete(simulator.id)
      openDialogs.delete(dialog)
      dialogsEndedAt = Date.now()
      lookAtWindow(WINDOW_GRACE_MS)
      showWaiting()
    }
  })

  on('session.state', async ($, e, next) => {
    sessionState = e.status
    if (e.status !== 'waiting') macWaits = undefined
    showWaiting()
    if (tools !== undefined) {
      if (e.status === 'busy' && !hasSeenTurn) session?.takeUpTurn()
      if (e.status === 'idle') settleIdle()
      if (e.status === 'waiting') {
        // A moment later its request is on the phone, or the user has answered it here.
        const cause = e.waitingFor === 'permission prompt' || e.waitingFor === 'sandbox request' ? 'permission' : 'window'
        session?.after(1_000, () => {
          if (sessionState !== 'waiting') return
          macWaits = cause
          showWaiting()
        })
      }
      // Whatever a stop held back may enter now.
      prompts.flush(COMMAND_MS)
    }
    if (e.status !== 'waiting') {
      endDialogs(undefined)
      closeWindow($)
    } else if (e.waitingFor !== 'dialog open' && (await isOn($))) {
      // `dialog open` is a menu the user opened, so they are here.
      watchWindow()
    }
    return next(e)
  })

  on('classic.Elicitation', async ($, e, next) => {
    const beneath = await next(e)
    if (await isOn($)) {
      openForm = { server: e.mcp_server_name, message: e.message }
      watchWindow()
    }
    return beneath
  })

  on('classic.ElicitationResult', async ($, e, next) => {
    openForm = undefined
    closeWindow($)
    return next(e)
  })

  // While one dialog stays open, session.state does not tell that another one was answered.
  on('tool.run', { tool: /^(Bash|mcp__.+)$/ }, async ($, e, next) => {
    const key = callKey({ tool: e.tool, input: e as unknown as Card['input'] })
    // Whatever held it up before it began has been answered.
    endRing(toolCalls.get(e.tool_use_id))
    const begun = answered.find(a => a.agentId === e.agentId && callKey(a) === key)
    if (begun) answered = answered.filter(a => a !== begun)
    else endDialogs(e.agentId, dialog => callKey(dialog) === key)
    return next(e)
  })

  // These ask with a card of their own while they run, and the session only looks busy.
  on('tool.run', { tool: CARD_TOOLS }, async ($, e, next) => {
    if (tools === undefined) return next(e)
    return besideCard(e.tool_use_id, { tool: e.tool, input: argumentsOf(e) }, 'running', WINDOW_GRACE_MS, () => next(e))
  })

  // Without a permission dialog of Claude Code nothing tells that the app asks: the call only hangs.
  on('tool.run', { tool: APP_SIMULATOR }, async ($, e, next) => {
    if (tools === undefined) return next(e)
    const input = argumentsOf(e)
    const card = { tool: e.tool, input, isKept: true }
    const isStarting = input.action === 'attach' || input.action === 'launch'
    const ran = worksInApp.has(namedInApp(input)) ? await next(e) : await besideCard(e.tool_use_id, card, 'probable', isStarting ? STUCK_STARTING_MS : STUCK_MS, () => next(e))
    await learnFromApp($, input, ran).catch(() => undefined)
    return ran
  })

  on('tool.run', { tool: OUR_SIMULATOR }, async ($, e, next) => {
    const input = argumentsOf(e)
    const device = deviceIn(input)
    if (!device && input.action !== 'list') return { deny: STEERING_AWAY }
    if (device && input.action !== 'list') {
      const sessionId = await $.session.id()
      const before = await granted($)
      if (askedCalls.delete(askedAs(input, agentOf(e)))) {
        await grant($, device, sessionId)
        // The same question may still be open for another call.
        for (const dialog of openDialogs) if (dialog.simulator?.id === device.id) dialog.end({ status: 'decided', outcome: { verdict: 'allow', spoken: false } })
      } else if (before.some(({ id }) => id === device.id)) {
        if (before.at(-1)?.id !== device.id) await grant($, device, sessionId)
      } else if (await wasAsked($, device)) return { deny: noOtherWay(device.name) }
    }
    const { value, failure, reason } = await steer($, input, device, next.signal)
    if (isUnknownCommand(reason)) service.canSteer = false
    if (value === undefined) return { deny: isUnknownCommand(reason) ? STEERING_UNKNOWN : failure === 'down' || failure === 'missing' ? STEERING_AWAY : notSteered(reason) }
    const picture = value.image ? await $.fs.read(value.image, { as: 'bytes' }).catch(() => undefined) : undefined
    const said = [simulatorResult(value, picture !== undefined), value.image && !picture ? NO_PICTURE : ''].filter(Boolean).join('\n')
    if (value.problem && !value.text && !picture) return { deny: said }
    return {
      result: said,
      content: [{ type: 'text', text: said }, ...(picture ? [{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: picture.base64 } }] : [])],
    }
  }).catch(() => ({ deny: notSteered() }))

  on('classic.PostToolUse', async ($, e, next) => {
    // A simulator or page that the session uses can be shown without Claude naming it. Nobody waits for it, and nobody hears when it does not work.
    const seen = tools && seenIn(e.tool_name, (e.tool_input ?? {}) as Record<string, unknown>, e.tool_response)
    if (seen) void noteLive($, e.session_id, e.cwd, seen).catch(() => undefined)
    endDialogs(e.agent_id, dialog => dialog.tool === e.tool_name && JSON.stringify(dialog.input) === JSON.stringify(e.tool_input))
    const beneath = await next(e)
    // A message that is about to enter brings its own hint.
    if (e.agent_id !== undefined || !isPhoneHere || isToldAboutPhone || prompts.isWaiting()) return beneath
    isToldAboutPhone = true
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), NOW_ON_PHONE] }
  })

  // What Claude hands over here belongs into the chat too. Nobody waits for it.
  on('classic.PostToolUse', { tool_name: 'SendUserFile' }, async ($, e, next) => {
    const { files, caption } = e.tool_input as { files: string[]; caption?: string }
    if (tools !== undefined) {
      const handed = { sessionId: e.session_id, cwd: e.cwd, files: absolutePaths(files, e.cwd), text: caption }
      void bringFiles($, handed).catch(() => undefined)
    }
    return next(e)
  })

  on('classic.PostToolBatch', async ($, e, next) => {
    endDialogs(e.agent_id)
    if (e.agent_id === undefined) live.toolsEnded()
    return next(e)
  })

  on('classic.SubagentStop', async ($, e, next) => {
    endDialogs(e.agent_id)
    return next(e)
  })

  on('prompt.submit', async ($, e, next) => {
    if (e.origin.kind === 'task-notification') live.tasks.heard(e.text)
    if (e.isMeta || !['composer', 'bridge', 'sdk'].includes(e.origin.kind)) return next(e)
    for (const call of openCalls.values()) if (call.isMain) call.endHere(TYPED_INSTEAD)
    if (e.origin.kind === 'composer') openAgentDialogsHere()
    unanswered = undefined
    turnCount += 1
    wasStopped = isUnanswered = false
    if (isTurnRunning && isPhoneHere) isLeaving = true
    else await setOnPhone($, false)
    await dropStopped($)
    // "Bakıp haber vereceğim" is over: the phone may ring again for what comes at the end of a turn.
    if (await isOn($)) void announce($, { enabled: true, online: true, isHere: true }).catch(() => undefined)
    if (await turnOnByItself($, e.text).catch(() => false)) return next({ ...e, context: [...(e.context ?? []), rule()] })
    return next(e)
  })

  on('classic.UserPromptSubmit', async ($, e, next) => {
    const prompt = prompts.find(e.prompt)
    // Taken back while Claude Code held it: it belongs to the conversation before this one, or calls were switched off since.
    if (!prompt && prompts.isStray(e.prompt)) return { block: notHere(), suppressOriginalPrompt: true }
    const beneath = await next(e)
    if (beneath.block === undefined) lastSaid = e.prompt
    if (beneath.block !== undefined) return beneath
    const changed = await changedLanguage($)
    const context = [...(beneath.additionalContext ?? []), ...changed]
    const known = changed.length > 0 ? { ...beneath, additionalContext: context } : beneath
    if (!prompt) return known
    prompts.enter(prompt)
    wasStopped = false
    if (prompt.isFromPlugin || tools === undefined) return known
    isUnanswered = true
    await nowOnPhone($)
    isToldAboutPhone = true
    return { ...beneath, additionalContext: [...context, fromPhone(e.prompt), ...(tuning.ultracode ? [ULTRACODE] : [])] }
  })

  on('classic.Interrupt', async ($, e, next) => {
    if (e.source === 'user') {
      wasStopped = true
      prompts.dropOrphans()
    }
    return next(e)
  })

  on('turn.start', async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    isTurnRunning = hasSeenTurn = true
    turnId = e.turnId
    turnCount += 1
    failure = undefined
    live.turnStarted()
    // Before anything of the new turn: the older question must not appear below the newer answer.
    releaseHeld($)
    if (isLeaving) await setOnPhone($, false)
    if (tools !== undefined) {
      void session?.keepTurn(e.turnId)
      // Somebody typed on the Mac: what a stop held back may enter now.
      prompts.flush()
    }
    await $.state.set(ENDED, null)
    writing = new Bubbles()
    written = []
    isUnseen = true
    // Claude went on by itself, for example after a background command: a yes from now on could meet a newer question.
    // The last copy and a question of the last process stay, because nothing would replace them. Their answer names the question.
    const stopped = (await $.state.get(STOPPED)).value
    if (!stopped?.isCut && !isLastCopy(stopped?.unanswered)) await dropStopped($, 'cancelled')
    return next(e)
  })

  // Only listens: every piece goes on as it came, and nothing here waits.
  on('turn.step', async function* ($, e, next) {
    const pieces = next(e)
    prompts.read(e.agentId)
    if (tools === undefined) return yield* pieces
    if (e.agentId !== undefined) return yield* pieces
    isTurnRunning = hasSeenTurn = true
    turnId = e.turnId
    learnTuning({ model: e.model, effort: typeof e.effort === 'string' ? e.effort : undefined })
    live.stepStarted()
    showWaiting()
    written = []
    sendWritten($, [writing.end()])
    const step = new StepText(writing)
    for (;;) {
      const piece = await pieces.next()
      if (piece.done) {
        const { answer, toolUses } = piece.value
        if (answer.trim()) isUnseen = false
        sendWritten($, step.end(answer, toolUses.length > 0))
        live.stepEnded(toolUses)
        showWaiting()
        return piece.value
      }
      sendWritten($, step.add(piece.value))
      if (piece.value.kind === 'text') heardFromClaude()
      live.chunk(piece.value, isPhoneHere)
      yield piece.value
    }
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    isTurnRunning = false
    hasSeenTurn = true
    openForm = undefined
    closeWindow($)
    prompts.readInTools()
    if (tools !== undefined) void session?.keepTurn(null)
    // The phone was silent for a day already; the same question must not ring it again.
    const isRepeated = wasUnanswered
    wasUnanswered = false
    const isAnswer = e.reason === 'answer'
    if (isUnseen && isAnswer) sendWritten($, writing.add(e.answer))
    const rest = writing.end()
    const isReply = isPhoneHere
    // The question comes with its own bubble a moment later.
    held = isReply && isAnswer && !isRepeated && openQuestion(e.answer) !== undefined ? rest : ''
    const last = isReply && !held && rest && tools !== undefined ? { messageId: newId(), text: rest } : undefined
    // What was kept until the user turned up on the phone comes first.
    sendWritten($, [])
    if (last) session?.send([{ ...last, isLast: isAnswer }])
    if (isReply && tools !== undefined) sayHowItEnded(e, ownAbort === e.turnId, isRepeated || Boolean(rest))
    if (!isAnswer && tools !== undefined) live.tasks.helpers(await runningAgents($))
    if (!live.tasks.isEmpty) live.doing.begin('background')
    void live.turnEnded(held !== '', () => !isTurnRunning)
    if (isAnswer && (await isOn($))) {
      const ended: EndedTurn = { turn: turnCount, answer: e.answer, isAsked: isRepeated, ...(isReply && { held }), ...(last && { last }) }
      // Claude may go on by itself before the phone has the question: then it is asked after that turn.
      const question = isRepeated ? undefined : openQuestion(e.answer)
      if (question !== undefined && unanswered?.draft.prompt !== question) unanswered = { draft: stoppedDraft(e.answer, question, ended.held), timesAsked: 0 }
      await $.state.set(ENDED, ended)
      // The service has the last bubble by then, so a reload must not send it again.
      if (last) void outbox.then(() => keepEnded($, ended.turn, { ...ended, last: undefined }))
      // A prompt typed during the turn starts the next one at once: then nobody is waiting.
      $.clock.after(1_500, () => void afterTurn($, ended))
    }
    return next(e)
  })

  on('classic.Stop', async ($, e, next) => {
    live.tasks.listed(e.background_tasks ?? [])
    if (live.tasks.isEmpty) live.doing.end('background')
    else if (!isTurnRunning) live.doing.begin('background')
    return next(e)
  })

  // An API error or a usage limit ended the turn.
  on('classic.StopFailure', async ($, e, next) => {
    if (e.agent_id === undefined && tools !== undefined) {
      const isLimit = e.error === 'rate_limit'
      const until = isLimit ? await endOfLimit($, `${e.last_assistant_message ?? ''} ${e.error_details ?? ''}`).catch(() => undefined) : undefined
      failure = { kind: e.error, until }
      if (isLimit) beginLimit(until)
    }
    return next(e)
  })
}
