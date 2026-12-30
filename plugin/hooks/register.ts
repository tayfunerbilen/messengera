import type { EngineInterface, PluginState, Register } from 'claude-code'

import { cancelRequest, era, rest, runLong, sendFiles, sendMessage, waitUntilClosed, WAIT_MS, type Closed, type Draft, type Failure, type InboxMessage, type Reply } from './era'
import { Bubbles, StepText } from './bubbles'
import { absolutePaths, callDraft, failedNote, isPhonePicture, openQuestion, permissionDecision, permissionDraft, refusedNote, sentence, stoppedDraft, WAITS_SCHEMA, waitsPrompt, waitsVerdict, windowDraft, type CallInput } from './requests'
import {
  answerTo,
  asPrompt,
  CALL_USER,
  callResult,
  FILES_INTERRUPTED,
  filesResult,
  fromPhone,
  isSaidInCall,
  missingImages,
  noFilesSent,
  NOW_ON_PHONE,
  refusedByService,
  RULE,
  RULE_FOR_AGENTS,
  RULE_OFF,
  SEND_FILES,
  TYPED_INSTEAD,
  wroteInstead,
  wroteUnclear,
  wroteWhileBusy,
} from './words'
import type { EndedTurn, Unanswered } from '../types'

type Stopped = NonNullable<PluginState['callme']['stopped']>

const IS_ON = { plugin: 'callme', key: 'isOn' } as const
const STOPPED = { plugin: 'callme', key: 'stopped' } as const
const ON_PHONE = { plugin: 'callme', key: 'isOnPhone' } as const
const ENDED = { plugin: 'callme', key: 'ended' } as const
const RECEIVED = { plugin: 'callme', key: 'received' } as const

/** Claude goes on by itself again and again, for example with a scheduled prompt: the same question must not ring the phone each time. */
const MOST_TIMES_ASKED = 3

const HELP = 'Kullanım: /callme on, /callme off, /callme durum veya /callme burada'

/** call_user calls that are waiting now. `endHere` ends one with a text for the model. */
const openCalls = new Map<string, { isMain: boolean; endHere: (result: string, by?: 'chat') => void }>()

/** A permission, question or plan dialog that is on the phone too. `end` closes it there: with a decision, or because it was settled here. */
type Dialog = {
  agentId?: string
  tool: string
  input: Record<string, unknown>
  requestId?: string
  end: (how: Closed, by?: 'chat') => void
}
const openDialogs = new Set<Dialog>()

/** `isClear`: no dialog was open beside it for a whole grace period. */
type OpenWindow = { requestId?: string; isClear: boolean }
/** A window here that only the Mac can answer. It is put on the phone once it has been open for a while. */
let openWindow: OpenWindow | undefined
/** The form or sign-in of an MCP server that is open now. */
let openForm: { server: string; message: string } | undefined
const WINDOW_GRACE_MS = 10_000

let isBound = false
/** A person sits at a terminal; false in the desktop app. */
let isTerminal = false
let isTurnRunning = false
/** Counts turns and local prompts, so that a late verdict about an older turn is dropped. */
let turnCount = 0
/** A call of this turn expired without an answer. */
let wasUnanswered = false
/** The question a turn ended with, until the person answers it or writes something else. */
let unanswered: Unanswered | undefined
/** What Claude writes in this turn, cut into bubbles, and the ones that wait for the phone. */
let writing = new Bubbles()
let written: string[] = []
/** The end of the last answer, held back because it asks something: its question brings it along a moment later. */
let held = ''
/** Nothing of this turn's text passed by as it was written. */
let isUnseen = true
/** The same as the state `isOnPhone`, at hand while text streams. */
let isPhoneHere = false
/** Claude knows that its words are read on the phone. */
let isToldAboutPhone = false
/** Messages leave one after the other, in the order they were written. */
let outbox: Promise<void> = Promise.resolve()
/** Prompts from the phone that are on their way into the session. */
const promptsFromPhone = new Set<string>()
let saidUnreachable = false
let isPhonePaired: boolean | undefined
/** Ends the loop that reads the phone's messages for this session. */
let listening: { sessionId: string; loop: AbortController } | undefined
/** What Claude can use while calls are on; undefined while they are off. */
let tools: { dispose: () => Promise<void> }[] | undefined

/** The answers go where the user last wrote or decided. */
async function setOnPhone($: EngineInterface, isHere: boolean) {
  isPhoneHere = isHere
  if (!isHere) isToldAboutPhone = false
  await $.state.set(ON_PHONE, isHere)
}
const nowOnPhone = ($: EngineInterface) => setOnPhone($, true)

/** Sends what is complete. Without the phone it is kept, in case the user turns up there before the next step. */
function sendWritten($: EngineInterface, more: string[], isEnd = false) {
  written.push(...more.filter(Boolean))
  if (!isPhoneHere || tools === undefined || written.length === 0) return
  const texts = written
  written = []
  // Asked now: after a /resume the process goes on with another session, while these may still wait for the service.
  const from = Promise.all([$.session.id(), $.session.cwd()]).catch(() => undefined)
  outbox = outbox.then(async () => {
    const [sessionId, cwd] = (await from) ?? []
    if (sessionId === undefined || cwd === undefined) return
    for (const [i, text] of texts.entries()) await sendMessage($, { sessionId, cwd, text, isLast: isEnd && i === texts.length - 1 })
  }).catch(() => undefined)
}

/** The question did not go to the phone, so its text comes as an ordinary message. */
function releaseHeld($: EngineInterface) {
  const text = held
  held = ''
  if (text) sendWritten($, [text], true)
}

/** The phone shows "yazıyor…" while a turn runs. Behind the messages, so it never stops before the last one is there. */
function showWorking($: EngineInterface) {
  outbox = outbox.then(async () => {
    if (tools !== undefined) await announce($, { enabled: true, online: true })
  }).catch(() => undefined)
}

async function submitFromPhone($: EngineInterface, text: string) {
  promptsFromPhone.add(text)
  try {
    return await $.prompt.submit({ text, asUser: true })
  } finally {
    promptsFromPhone.delete(text)
  }
}

const isOn = async ($: EngineInterface) => (await $.state.get(IS_ON)).value === true

const SETUP: Record<Failure, string> = {
  missing: 'era komutu bulunamadı.',
  down: 'Messengera servisi çalışmıyor. Başlatmak için terminalde: era install',
  unpaired: 'Eşleştirilmiş bir telefon yok. Eşleştirmek için terminalde: era pair',
  error: 'Messengera servisi hata verdi. Kontrol için terminalde: era doctor',
}

function sayUnreachable($: EngineInterface, failure: Failure) {
  if (saidUnreachable) return
  saidUnreachable = true
  $.ui.log(`${SETUP[failure]} Servis dönene kadar telefonun çalmayacak, Claude Code her zamanki gibi çalışır.`)
}

async function announce($: EngineInterface, state: { enabled: boolean; online: boolean }, sessionId?: string) {
  const reply = await era($, 'session', { sessionId: sessionId ?? (await $.session.id()), cwd: await $.session.cwd(), working: isTurnRunning, ...state })
  if (reply.value) isPhonePaired = reply.value.phonePaired
  return reply
}

/** Sixteen seconds: launchd starts a crashed service again after ten. */
const RESTART_TRIES = 8

/** Nobody has to be told: `/callme on` has done that. The phone may have been paired since. */
async function hasNoPhone($: EngineInterface) {
  if (isPhonePaired === false) await announce($, { enabled: true, online: true })
  return isPhonePaired === false
}

/** `isSettled`: nobody needs the request any more. */
async function createRequest($: EngineInterface, draft: Draft, isSettled = () => false): Promise<Reply<{ requestId: string }>> {
  if (await hasNoPhone($)) return { failure: 'unpaired' }
  const input = { sessionId: await $.session.id(), cwd: await $.session.cwd(), ...draft }
  let reply = await era($, 'request', input)
  // The service may be starting again, for example after an update. Once it is known to be away, nobody waits for it.
  for (let tries = 0; reply.failure === 'down' && !saidUnreachable && tries < RESTART_TRIES && !isSettled(); tries++) {
    await rest($, tries)
    if (!isSettled()) reply = await era($, 'request', input)
  }
  if (reply.value) saidUnreachable = false
  else if (reply.reason) $.ui.log(`Bu soru telefonuna gönderilemedi: ${reply.reason}`)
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
  $.ui.status(isWaiting ? 'telefonundan cevap bekleniyor; buradan cevaplamak için önce durdur, sonra yaz' : 'aramalar açık')
}

async function start($: EngineInterface) {
  tools ??= await Promise.all([$.tool.register(CALL_USER), $.tool.register(SEND_FILES)])
  showStatus($)
  const reply = await announce($, { enabled: true, online: true })
  void listen($)
  return reply
}

function stopListening() {
  listening?.loop.abort()
  listening = undefined
}

async function stop($: EngineInterface) {
  stopListening()
  openWindow = undefined
  unanswered = undefined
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
  const problem = failure
    ? `Ama şu an arayamaz: ${SETUP[failure]}`
    : !value?.phonePaired && `Ama şu an arayamaz: ${SETUP.unpaired}`
  return ['Aramalar açık. Claude sana ihtiyaç duyduğunda iPhone\'un çalacak.', problem].filter(Boolean).join('\n')
}

async function turnOff($: EngineInterface) {
  await $.state.set(IS_ON, false, { lasts: 'transcript' })
  await $.state.set(STOPPED, null)
  await $.state.set(ENDED, null)
  await setOnPhone($, false)
  await stop($)
  await era($, 'cancel', { sessionId: await $.session.id(), reason: 'cancelled' })
  await announce($, { enabled: false, online: true })
}

async function describeState($: EngineInterface) {
  const enabled = await isOn($)
  const { value, failure } = await announce($, { enabled, online: true })
  return [
    `Bu oturumda aramalar ${enabled ? 'açık' : 'kapalı'}.`,
    failure ? SETUP[failure] : 'Messengera servisi çalışıyor.',
    value && (value.phonePaired ? 'Telefon eşleştirilmiş.' : SETUP.unpaired),
    HELP,
  ]
    .filter(Boolean)
    .join('\n')
}

// ---- Files for the phone

type HandedOver = { sessionId: string; cwd: string; files: string[]; text?: string }

/** Behind what Claude wrote before, but later messages do not wait for the conversion. */
async function bringFiles($: EngineInterface, handed: HandedOver) {
  await outbox
  if (tools === undefined || (await hasNoPhone($))) return
  const { value, failure, reason } = await sendFiles($, { ...handed, isHere: isPhoneHere })
  if (failure && !reason) return $.ui.log(`Dosya telefonuna gönderilemedi. ${SETUP[failure]}`)
  const note = value ? refusedNote(value.refused) : `Dosya gönderilemedi. ${sentence(reason ?? '')}`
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
  while (!signal.aborted) {
    const { value } = await era($, 'inbox', { sessionId, timeoutMs: WAIT_MS }, signal)
    if (signal.aborted) return
    if (value === undefined) {
      // A restarted service has to learn again that this session is here, before the next long wait.
      do {
        await $.clock.sleep(pause)
        pause = Math.min(pause * 2, 60_000)
        if (signal.aborted) return
      } while ((await announce($, { enabled: true, online: true }, sessionId)).failure !== undefined)
      saidUnreachable = false
      continue
    }
    pause = 2_000
    let isNew = false
    for (const message of value.messages) isNew = (await receive($, message)) || isNew
    // Messages stay in the inbox until their turn starts: do not spin on them.
    if (value.messages.length > 0 && !isNew) await $.clock.sleep(2_000)
  }
}

async function receive($: EngineInterface, message: InboxMessage) {
  const { value: received = [] } = await $.state.get(RECEIVED)
  const known = received.find(m => m.id === message.id)
  if (known) {
    // Still in the inbox although it was settled: the acknowledgement got lost.
    if (known.delivered !== undefined) await era($, 'ack', { messageId: known.id, delivered: known.delivered })
    return false
  }
  const open = (await $.state.get(STOPPED)).value
  // Claude never wrote a question that a small model worded: the answer has to bring it along.
  const isToGuessed = open?.unanswered?.isGuessed === true && message.requestId === open.requestId
  const said = isToGuessed ? answerTo(open.question, message.text) : message.text
  // Right after a turn its question is not on the phone yet: a "yes" from there means something else.
  const isUnseenYet = held !== '' || Boolean((await $.state.get(ENDED)).value)
  // Said in a call that was about no request. A question on the phone would have come up there first, so the user has not heard this one.
  const isSaid = message.requestId === undefined && isSaidInCall(message.text)
  const text = isTurnRunning || isUnseenYet || (isSaid && open?.question !== undefined) ? wroteWhileBusy(said) : said
  await $.state.set(RECEIVED, [...received.slice(-49), { id: message.id, text }])

  await nowOnPhone($)
  // The last copy of an older question may still be open while Claude works.
  const isStoppedOpen = Boolean(open)
  // The session is blocked in a call or a dialog and could not read the message otherwise.
  const calls = [...openCalls.values()].filter(call => call.isMain)
  const dialogs = [...openDialogs].filter(dialog => dialog.agentId === undefined)
  // The message answers what it names, or the only thing that waits.
  const isOnlyOne = message.requestId === undefined && !isSaid && !isStoppedOpen && calls.length + dialogs.length === 1
  const dialog = [...openDialogs].find(d => d.requestId !== undefined && d.requestId === message.requestId) ?? (isOnlyOne ? dialogs[0] : undefined)
  const call = openCalls.get(message.requestId ?? '') ?? (isOnlyOne ? calls[0] : undefined)
  if (dialog || call || (calls.length > 0 && !isSaid)) {
    if (dialog) dialog.end({ status: 'decided', outcome: { verdict: 'instruct', text: message.text, spoken: false } }, 'chat')
    else if (call) call.endHere(wroteInstead(message.text), 'chat')
    else calls.forEach(c => c.endHere(wroteUnclear(message.text), 'chat'))
    await settle($, message.id, true)
    return true
  }

  // Words that answer nothing leave the open question alone: it goes with the new turn and comes back after it.
  if (!isSaid) {
    unanswered = undefined
    await dropStopped($, 'resolvedLocally', 'chat')
  }
  void submitFromPhone($, text).then(
    entered => settle($, message.id, entered.drop === undefined),
    () => settle($, message.id, false),
  )
  return true
}

async function settle($: EngineInterface, messageId: string, delivered: boolean) {
  const { value: received = [], version } = await $.state.get(RECEIVED)
  if (received.find(m => m.id === messageId)?.delivered !== undefined) return
  const { isSet } = await $.state.set(
    RECEIVED,
    received.map(m => (m.id === messageId ? { ...m, delivered } : m)),
    { ifVersion: version },
  )
  if (!isSet) return settle($, messageId, delivered)
  await era($, 'ack', { messageId, delivered })
}

// ---- Turns that end with a question or an error

/** Asks a small model whether a turn without a plain question waits for the user all the same. */
async function guessQuestion($: EngineInterface, answer: string) {
  if (!answer.trim()) return undefined
  try {
    const reply = await $.model.complete({ model: 'haiku', prompt: waitsPrompt(answer), schema: WAITS_SCHEMA, maxTokens: 300, timeoutMs: 15_000 })
    return reply.isAnswered ? waitsVerdict(reply.text) : undefined
  } catch {
    return undefined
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
      unanswered = { draft: stoppedDraft(answer, question, ended.held), timesAsked: (isSame && unanswered?.timesAsked) || 0, ...(isGuessed && { isGuessed }) }
      if (await tellAboutStop($, unanswered.draft, unanswered)) held = ''
    }
  }
  if (turn === turnCount) releaseHeld($)
  await keepEnded($, turn, null)
  // Without a new question the one of an earlier turn is still open, if only Claude itself went on since.
  if (isAsked || question !== undefined || !unanswered || isLastCopy(unanswered) || !(await isStill())) return
  // Newer messages may stand between: the question comes with everything it is about.
  await tellAboutStop($, { ...unanswered.draft, newDetail: undefined }, unanswered)
}

/** Changes what is kept about a turn, unless a newer one has ended since. */
async function keepEnded($: EngineInterface, turn: number, ended: EndedTurn | null) {
  const { value, version } = await $.state.get(ENDED)
  if (value?.turn === turn) await $.state.set(ENDED, ended, { ifVersion: version })
}

const isLastCopy = (asked?: Unanswered) => asked?.timesAsked === MOST_TIMES_ASKED

/** Tells whether the phone has the question now. */
async function tellAboutStop($: EngineInterface, draft: Draft, asked: Unanswered): Promise<boolean> {
  const requestId = (await createRequest($, draft, () => isTurnRunning || asked !== unanswered)).value?.requestId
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

async function followStopped($: EngineInterface, { requestId, question, unanswered: asked }: Stopped) {
  const closed = await waitUntilClosed($, requestId, true)
  if (!(await takeStopped($, requestId))) return
  // The service closes this request while it creates one for a newer question: that one stays.
  if (!asked || unanswered === asked) unanswered = undefined
  if (closed.status === 'lost') void cancelRequest($, requestId, 'cancelled')
  if (closed.status !== 'decided') return
  // The last copy stays open while Claude goes on, so a newer question may have come up since.
  const text = asPrompt(closed.outcome, question, isTurnRunning || isLastCopy(asked) || asked?.isGuessed)
  if (!text) return
  await nowOnPhone($)
  await submitFromPhone($, text)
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

function watchWindow($: EngineInterface) {
  if (openWindow) return
  const watched: OpenWindow = { isClear: true }
  openWindow = watched
  lookAgain($, watched)
}

const lookAgain = ($: EngineInterface, watched: OpenWindow) =>
  $.clock.after(WINDOW_GRACE_MS, () => void tellAboutWindow($, watched))

async function tellAboutWindow($: EngineInterface, watched: OpenWindow) {
  if (openWindow !== watched || !(await isOn($))) return
  // A dialog that is on the phone has a request of its own. Another window may be open beside it, or come right after it.
  const isClear = openDialogs.size === 0
  if (!isClear || !watched.isClear) {
    watched.isClear = isClear
    return void lookAgain($, watched)
  }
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
  await submitFromPhone($, wroteWhileBusy(answerTo(draft.prompt, closed.outcome.text)))
}

function closeWindow($: EngineInterface) {
  const requestId = openWindow?.requestId
  openWindow = undefined
  if (requestId !== undefined) void cancelRequest($, requestId, 'resolvedLocally')
}

// ---- Hooks

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    isBound = true
    isTerminal = e.isInteractive
    await $.command.register({
      name: 'callme',
      description: 'Claude sana ihtiyaç duyduğunda iPhone\'unu arasın',
      argumentHint: '[on|off|durum|burada]',
      immediate: true,
    })
    isPhoneHere = (await $.state.get(ON_PHONE)).value === true
    if (await isOn($)) {
      await start($)
      const { value: stopped } = await $.state.get(STOPPED)
      if (stopped) {
        unanswered = stopped.unanswered
        void followStopped($, stopped)
      }
      const { value: ended } = await $.state.get(ENDED)
      if (ended) {
        const again = { ...ended, turn: turnCount }
        await $.state.set(ENDED, again)
        held = ended.held ?? ''
        if (ended.last) sendWritten($, [ended.last], true)
        void afterTurn($, again)
      }
    }
    return next(e)
  })

  // A /resume inside the running process brings the switch back without a session.start.
  on('state.set', { plugin: 'callme', key: 'isOn' }, async ($, e, next) => {
    const set = await next(e)
    if (isBound && next.origin.plugin === 'engine') await (e.value === true ? start($) : stop($))
    return set
  })

  on('session.end', async ($, e, next) => {
    const wasOn = tools !== undefined
    stopListening()
    if (wasOn && e.reason !== 'unload') {
      // Nobody waits for these any more, and they would still ring.
      await era($, 'cancel', { sessionId: e.sessionId, reason: 'cancelled' })
      await announce($, { enabled: true, online: false }, e.sessionId)
    }
    // After /clear and /resume the process goes on with another conversation.
    if (e.reason === 'clear' || e.reason === 'resume') await stop($)
    if (e.reason === 'unload') await announce($, { enabled: false, online: false }, e.sessionId)
    return next(e)
  })

  on('command.run', { command: 'callme' }, async ($, e) => {
    switch (e.args.trim().toLocaleLowerCase('tr')) {
      case 'on':
      case 'aç':
        return { text: await turnOn($), context: [RULE] }
      case 'off':
      case 'kapat': {
        const wasOn = await isOn($)
        await turnOff($)
        return { text: 'Aramalar kapalı.', ...(wasOn && { context: [RULE_OFF] }) }
      }
      case 'burada':
        return {
          text: openAgentDialogsHere() > 0 ? 'Alt ajanın izin penceresi burada açılıyor.' : 'Telefonunda bekleyen bir alt ajan izni yok.',
          isTextDisplayOnly: true,
        }
      case '':
      case 'durum':
        return { text: await describeState($), isTextDisplayOnly: true }
      default:
        return { text: HELP, isTextDisplayOnly: true }
    }
  })

  on('classic.SessionStart', { source: 'compact' }, async ($, e, next) => {
    const beneath = await next(e)
    if (!(await isOn($))) return beneath
    isToldAboutPhone = false
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), RULE] }
  })

  on('classic.SubagentStart', async ($, e, next) => {
    const beneath = await next(e)
    if (!(await isOn($))) return beneath
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), RULE_FOR_AGENTS] }
  })

  // Answered at tool.call, ahead of the permission check: calling the user must not need the user's permission.
  on('tool.call', { tool: 'mcp__callme__call_user' }, async ($, e, next) => {
    const draft = callDraft(e as unknown as CallInput, await $.session.cwd())
    if (!draft.summary || !draft.prompt) return { deny: 'summary and question are needed. The user was not called.' }
    const missing: string[] = []
    for (const image of draft.images ?? []) if (!(await $.fs.exists(image))) missing.push(image)
    if (missing.length > 0) return { deny: missingImages(missing) }

    const { value: made, reason } = await createRequest($, draft)
    if (made === undefined) return reason ? { deny: refusedByService(reason) } : { result: callResult({ status: 'unavailable' }) }
    const { requestId } = made

    const isMain = e.agentId === undefined
    if (isMain) {
      unanswered = undefined
      // Not awaited: after an Esc it fails, and the call below still has to be taken back.
      void dropStopped($, 'cancelled').catch(() => undefined)
    }
    let endedBy: 'chat' | undefined
    const endedHere = new Promise<string>(end =>
      openCalls.set(requestId, {
        isMain,
        endHere: (text, by) => {
          endedBy ??= by
          end(text)
        },
      }),
    )
    if (isTerminal) {
      $.ui.notice(e.tool_use_id, isMain ? 'Telefonundan cevap bekleniyor. Buradan yazarak da cevaplayabilirsin.' : 'Telefonundan cevap bekleniyor.')
    } else showStatus($)
    try {
      const ended = await Promise.race([waitUntilClosed($, requestId), endedHere, whenAborted(next.signal)])
      if (typeof ended !== 'string') {
        if (isMain && ended.status === 'expired') wasUnanswered = true
        if (ended.status === 'lost') void cancelRequest($, requestId, 'cancelled')
        if (ended.status === 'decided') await nowOnPhone($)
        return { result: callResult(ended) }
      }
      void cancelRequest($, requestId, ended === 'aborted' ? 'cancelled' : 'resolvedLocally', endedBy)
      return { result: ended === 'aborted' ? callResult({ status: 'cancelled' }) : ended }
    } finally {
      openCalls.delete(requestId)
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
    return sent?.value ? { result: filesResult(files, sent.value.refused) } : { deny: noFilesSent(sent?.reason) }
  }).catch(() => ({ deny: noFilesSent() }))

  on('classic.PermissionRequest', async ($, e, next) => {
    const beneath = await next(e)
    if (beneath.decision !== undefined || !(await isOn($))) return beneath
    const input = (e.tool_input ?? {}) as Record<string, unknown>
    if (isPhonePicture(e.tool_name, input, await $.env.get('HOME'))) return { ...beneath, decision: { behavior: 'allow' } }
    // An answer in the dialog does not abort this hook: the hooks below tell of it, maybe before the request exists.
    let isEndedHere = false
    let endedBy: 'chat' | undefined
    let end: Dialog['end'] = () => undefined
    const ended = new Promise<Closed>(resolve => {
      end = (how, by) => {
        if (isEndedHere) return
        isEndedHere = true
        endedBy = by
        resolve(how)
      }
    })
    const dialog: Dialog = { agentId: e.agent_id, tool: e.tool_name, input, end }
    openDialogs.add(dialog)
    try {
      const requestId = (await createRequest($, permissionDraft(e.tool_name, input), () => isEndedHere)).value?.requestId
      if (requestId === undefined) return beneath
      dialog.requestId = requestId
      if (isTerminal && e.agent_id !== undefined) {
        $.ui.log('Bir alt ajan izin istiyor, soru telefonunda. Buradan cevaplamak için: /callme burada')
      }
      const closed = await Promise.race([waitUntilClosed($, requestId), ended, whenAborted(next.signal)])
      if (isEndedHere || closed === 'aborted' || closed.status === 'lost') void cancelRequest($, requestId, 'resolvedLocally', endedBy)
      if (closed === 'aborted' || closed.status !== 'decided') return beneath
      await nowOnPhone($)
      const decision = permissionDecision(e.tool_name, input, closed.outcome)
      return decision ? { ...beneath, decision } : beneath
    } finally {
      openDialogs.delete(dialog)
    }
  })

  on('session.state', async ($, e, next) => {
    if (e.status !== 'waiting') {
      endDialogs(undefined)
      closeWindow($)
    } else if (e.waitingFor !== 'dialog open' && (await isOn($))) {
      // `dialog open` is a menu the user opened, so they are here.
      watchWindow($)
    }
    return next(e)
  })

  on('classic.Elicitation', async ($, e, next) => {
    const beneath = await next(e)
    if (await isOn($)) {
      openForm = { server: e.mcp_server_name, message: e.message }
      watchWindow($)
    }
    return beneath
  })

  on('classic.ElicitationResult', async ($, e, next) => {
    openForm = undefined
    closeWindow($)
    return next(e)
  })

  // While one dialog stays open, session.state does not tell that another one was answered.
  on('tool.run', { tool: 'Bash' }, async ($, e, next) => {
    endDialogs(e.agentId, dialog => dialog.tool === 'Bash' && dialog.input.command === e.command)
    return next(e)
  })

  on('classic.PostToolUse', async ($, e, next) => {
    endDialogs(e.agent_id, dialog => dialog.tool === e.tool_name && JSON.stringify(dialog.input) === JSON.stringify(e.tool_input))
    const beneath = await next(e)
    if (e.agent_id !== undefined || !isPhoneHere || isToldAboutPhone) return beneath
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
    return next(e)
  })

  on('classic.SubagentStop', async ($, e, next) => {
    endDialogs(e.agent_id)
    return next(e)
  })

  on('prompt.submit', async ($, e, next) => {
    if (e.isMeta || !['composer', 'bridge', 'sdk'].includes(e.origin.kind)) return next(e)
    for (const call of openCalls.values()) if (call.isMain) call.endHere(TYPED_INSTEAD)
    if (e.origin.kind === 'composer') openAgentDialogsHere()
    unanswered = undefined
    turnCount += 1
    await setOnPhone($, false)
    await dropStopped($)
    return next(e)
  })

  on('classic.UserPromptSubmit', async ($, e, next) => {
    const beneath = await next(e)
    if (!promptsFromPhone.has(e.prompt)) return beneath
    isToldAboutPhone = true
    return { ...beneath, additionalContext: [...(beneath.additionalContext ?? []), fromPhone(e.prompt)] }
  })

  on('turn.start', async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    isTurnRunning = true
    turnCount += 1
    // Before anything of the new turn: the older question must not appear below the newer answer.
    releaseHeld($)
    await $.state.set(ENDED, null)
    writing = new Bubbles()
    written = []
    isUnseen = true
    showWorking($)
    // Claude went on by itself, for example after a background command: a yes from now on could meet a newer question.
    // The last copy stays, because nothing would replace it. Its answer names the question.
    if (!isLastCopy((await $.state.get(STOPPED)).value?.unanswered)) await dropStopped($, 'cancelled')
    // After a reload nobody waits for the submit any more: the turn itself says the message arrived.
    const { value: received = [] } = await $.state.get(RECEIVED)
    const arrived = received.find(m => m.delivered === undefined && m.text === e.text)
    if (arrived) void settle($, arrived.id, true)
    return next(e)
  })

  // Only listens: every piece goes on as it came.
  on('turn.step', async function* ($, e, next) {
    const pieces = next(e)
    if (e.agentId !== undefined || tools === undefined) return yield* pieces
    written = []
    sendWritten($, [writing.end()])
    const step = new StepText(writing)
    for (;;) {
      const piece = await pieces.next()
      if (piece.done) {
        const { answer, toolUses } = piece.value
        if (answer.trim()) isUnseen = false
        sendWritten($, step.end(answer, toolUses.length > 0))
        return piece.value
      }
      sendWritten($, step.add(piece.value))
      yield piece.value
    }
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    isTurnRunning = false
    openForm = undefined
    closeWindow($)
    // The phone was silent for a day already; the same question must not ring it again.
    const isRepeated = wasUnanswered
    wasUnanswered = false
    const isAnswer = e.reason === 'answer'
    if (isUnseen && isAnswer) sendWritten($, writing.add(e.answer))
    const rest = writing.end()
    const isReply = isPhoneHere && e.reason !== 'aborted'
    // The question comes with its own bubble a moment later.
    held = isReply && isAnswer && !isRepeated && openQuestion(e.answer) !== undefined ? rest : ''
    const last = isReply && !held ? rest : undefined
    if (last) sendWritten($, [last], true)
    showWorking($)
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

  // An API error or a usage limit ended the turn. Nobody asks anything, so the chat says it without a question; an open one stays.
  on('classic.StopFailure', async ($, e, next) => {
    if (e.agent_id === undefined && (await isOn($))) {
      const note = {
        sessionId: await $.session.id(),
        cwd: await $.session.cwd(),
        text: failedNote(e.error, `${e.last_assistant_message ?? ''} ${e.error_details ?? ''}`),
        isNote: true,
      }
      // Behind what Claude still wrote. A prompt typed meanwhile goes on already: then there is nothing to tell.
      $.clock.after(1_500, () => {
        if (!isTurnRunning) outbox = outbox.then(() => sendMessage($, note)).catch(() => undefined)
      })
    }
    return next(e)
  })
}
