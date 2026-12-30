/** What the session does now. Only `writing` shows the three dots on the phone. */
export type Phase =
  | 'waitingForYou'
  | 'waitingAtMac'
  | 'compacting'
  | 'writing'
  | 'waitingForModel'
  | 'working'
  | 'limited'
  | 'stopped'
  | 'background'
  | 'idle'

export type Details = {
  /** The grey line in the chat. */
  text?: string
  /** The tool the text is about: the service falls back to its general words when it finds a secret in the text. */
  tool?: string
  cause?: 'permission' | 'window'
  /** When the usage limit ends. */
  until?: number
}

/** One thing Claude did in this turn. The list is only drawn inside the chat, never in a notification, so it may name a file, a page or what was searched for. */
export type Step = { id: number; kind: 'read' | 'edit' | 'run' | 'search' | 'web' | 'agent' | 'plan' | 'other'; text: string; object?: string; isDone: boolean; toolUse?: string }

/** Times are milliseconds since 1970 by the clock of the Mac. */
/** What was done between two texts of Claude. `after`: the bubble above it; without one its time tells the place. No `until`: it still goes on. */
export type StepGroup = { id: string; after?: string; since: number; until?: number; steps: readonly Step[] }

export type Activity = Details & { phase: Phase; since: number; groups?: readonly StepGroup[] }

/** Of several that fit, the first one is shown. */
const RANK: readonly Phase[] = ['waitingForYou', 'waitingAtMac', 'compacting', 'writing', 'waitingForModel', 'working', 'limited', 'stopped', 'background']

/** Everything that is true about the session at this moment. */
export class Doing {
  private parts = new Map<Phase, Activity>()
  private idleSince: number

  constructor(private readonly changed: () => void = () => undefined, private readonly clock: () => number = Date.now) {
    this.idleSince = clock()
  }

  has(phase: Phase) {
    return this.parts.has(phase)
  }

  /** The same words again are still the same step: `since` stays. */
  begin(phase: Phase, details: Details = {}, since = this.clock()) {
    const before = this.parts.get(phase)
    if (before && before.text === details.text && before.tool === details.tool && before.cause === details.cause && before.until === details.until) return
    this.parts.set(phase, { phase, ...details, since })
    this.changed()
  }

  end(...phases: Phase[]) {
    const ended = phases.filter(phase => this.parts.delete(phase))
    if (ended.length === 0) return
    if (this.parts.size === 0) this.idleSince = this.clock()
    this.changed()
  }

  now(): Activity {
    for (const phase of RANK) {
      const part = this.parts.get(phase)
      if (part && (part.until === undefined || part.until > this.clock())) return part
    }
    return { phase: 'idle', since: this.idleSince }
  }
}

export const THINKING = 'Düşünüyor'

const GENERAL: readonly [tool: RegExp, text: string][] = [
  [/^(Read|Grep|Glob|LSP)$/, 'Dosyalara bakıyor'],
  [/^(Edit|MultiEdit|Write|NotebookEdit)$/, 'Dosyaları düzenliyor'],
  [/^(WebSearch|WebFetch)$|^mcp__.*(browser|chrome|playwright)/i, 'İnternette araştırıyor'],
  [/^(Agent|Task)$/, 'Yardımcıları çalışıyor'],
  [/^Bash$/, 'Komut çalıştırıyor'],
]

/** Claude describes these itself, in words for people. */
export const isDescribed = (tool: string) => /^(Bash|Agent|Task)$/.test(tool)

const LONGEST = 60
const LONGEST_WORD = 24

/** Letters and digits mixed in one long word are a key, not a word. */
const KEY = /(?=[\w-]*[a-z])(?=[\w-]*\d[\w-]*\d)[\w-]{12,}/i
const ENGLISH = /\b(the|and|for|with|run|check|list|show|find|get|read|search|add|update|fix|install|build|create|to|of|from|into)\b/

// Turkish words, and nothing else. The same rule as in ActivityText.swift, for lines that are in small letters already.
/** A Turkish letter, or a longer word with an ending that English and commands do not have. */
const TURKISH = /[çğıöşüâîû]|\b[a-z]{3,}(ler|leri|lere|lerin|lerini|larini|yor|mek|mak|meyi|mayi)\b|\b(test|dosya|sonu[cç]|paket|sayfa|ekran|kod|sunucu)(ler|lar|u|yu|i|yi|a|ya)\b/
/** Signs of commands, an option, a file name or an address, a name in code. */
const TECHNICAL = /[/\\~$`=|<>{}@_*;&]|(^|\s)-+\w|(^|\s)\.\w|\w\.[a-z]\w{0,9}\b|\d(\.\d+){3}|:\d|\blocalhost\b/
// Not \b: to it, a Turkish letter ends a word, and "kırmızı" would hold the command "rm".
const PROGRAM =
  /(?<![\p{L}\d_])(git|npm|npx|pnpm|yarn|bun|deno|node|python\d?|pip\d?|ruby|gem|cargo|go|java|swift|xcodebuild|xcrun|simctl|make|cmake|docker|kubectl|helm|terraform|brew|apt|psql|mysql|sqlite\d?|redis-cli|mongo|curl|wget|ssh|scp|rsync|sudo|su|rm|mv|cp|ls|cd|cat|sed|awk|grep|find|kill|killall|pkill|chmod|chown|mkdir|rmdir|touch|echo|export|env|bash|zsh|sh|osascript|launchctl|defaults|codesign|openssl|claude|gh|aws|gcloud|vercel|railway)(?![\p{L}\d_])/u
const SECRET = /parola|[sş]ifre|anahtar|token|jeton|secret|password|passphrase|gizli|(?<!\p{L})pin(?!\p{L})|kimlik bilgi|credential/u

/** The description of a step as the phone may show it, or undefined: a lock screen is no place for a command, a path or a password. */
function shown(description: unknown, command: unknown): string | undefined {
  if (typeof description !== 'string') return undefined
  const line = description.replace(/\s+/g, ' ').trim().replace(/[.\s]+$/, '')
  // Not by the rules of Turkish: "Install" would get a Turkish letter.
  const words = line.replace(/İ/g, 'i').toLowerCase()
  // Commands have no end, so it is not enough to look for them: the words have to look Turkish.
  if (!TURKISH.test(words) || [TECHNICAL, KEY, PROGRAM, SECRET].some(sign => sign.test(words)) || words.split(' ').some(word => word.length > LONGEST_WORD)) return undefined
  if (!/[çğıöşüâîû]/.test(words) && ENGLISH.test(words)) return undefined
  if (typeof command === 'string' && command.trim().split(/\s/)[0]?.toLowerCase() === words.split(' ')[0]) return undefined
  if (line.length <= LONGEST) return line
  const head = line.slice(0, LONGEST)
  return `${head.slice(0, Math.max(head.lastIndexOf(' '), LONGEST - LONGEST_WORD)).replace(/[\s.,;:]+$/, '')}…`
}

const general = (tool: string) => GENERAL.find(([name]) => name.test(tool))?.[1] ?? 'Bir araç kullanıyor'

/** The line for the tools of one step. */
export function activityText(tools: readonly { name: string; input?: unknown }[]): { text: string; tool?: string } {
  for (const { name, input } of tools) {
    const { description: given, command } = (input ?? {}) as { description?: unknown; command?: unknown }
    const description = isDescribed(name) ? shown(given, command) : undefined
    if (description) return { text: `Şu an: ${description}`, tool: name }
  }
  const first = tools[0]?.name
  return first === undefined ? { text: THINKING } : { text: general(first), tool: first }
}

/** What is done, and what was done. */
const STEPS: readonly [tool: RegExp, kind: Step['kind'], now: string, done: string][] = [
  [/^(Read|LSP)$/, 'read', 'Dosya okuyor', 'Dosya okudu'],
  [/^(Grep|Glob)$/, 'search', 'Dosyalarda arıyor', 'Dosyalarda aradı'],
  [/^(Edit|MultiEdit|NotebookEdit)$/, 'edit', 'Dosya düzenliyor', 'Dosya düzenledi'],
  [/^Write$/, 'edit', 'Dosya yazıyor', 'Dosya yazdı'],
  [/^WebSearch$/, 'web', 'İnternette arıyor', 'İnternette aradı'],
  [/^WebFetch$/, 'web', 'Sayfa okuyor', 'Sayfa okudu'],
  [/^(Agent|Task)$/, 'agent', 'Yardımcı çalışıyor', 'Yardımcı çalıştı'],
  [/^(Bash|Monitor)$/, 'run', 'Komut çalıştırıyor', 'Komut çalıştırdı'],
  [/^(TodoWrite|Task(Create|Update|List|Get))$|__update_plan$/, 'plan', 'Planı güncelliyor', 'Planı güncelledi'],
  [/^ToolSearch$/, 'other', 'Araç hazırlıyor', 'Araç hazırladı'],
]

/** The phone shows a call and the files that were sent in ways of their own. */
const isOwn = (tool: string) => tool.startsWith('mcp__callme__')

function clean(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined
  const line = value.replace(/\s+/g, ' ').trim()
  if (!line || KEY.test(line.replace(/[-_.]/g, ' '))) return undefined
  return line.length > 80 ? `${line.slice(0, 79).trimEnd()}…` : line
}

const lastPart = (path: unknown) => (typeof path === 'string' ? clean(path.split('/').filter(Boolean).at(-1)) : undefined)

function objectOf(tool: string, input: Record<string, unknown>): string | undefined {
  switch (tool) {
    case 'Read':
    case 'Edit':
    case 'MultiEdit':
    case 'Write':
      return lastPart(input.file_path)
    case 'NotebookEdit':
      return lastPart(input.notebook_path)
    case 'WebSearch':
      return clean(input.query)
    case 'WebFetch':
      return typeof input.url === 'string' ? clean(/^https?:\/\/(?:www\.)?([^/?#:@]+)/.exec(input.url)?.[1]) : undefined
    case 'Agent':
    case 'Task':
      return clean(input.description)
  }
  return undefined
}

/** `mcp__claude_ai_Higgsfield__balance` is "Higgsfield". */
const serviceOf = (tool: string) => clean(tool.split('__')[1]?.replace(/^claude_ai_/, '').replace(/_/g, ' '))

export function stepOf(id: number, tool: string, given: unknown, isDone = false): Step | undefined {
  if (isOwn(tool)) return undefined
  const input = (given ?? {}) as Record<string, unknown>
  const [, kind, now, done] = STEPS.find(([name]) => name.test(tool)) ?? [undefined, 'other' as const, 'Araç kullanıyor', 'Araç kullandı']
  // Claude's own words for a command say more than any of ours.
  const words = kind === 'run' ? clean(input.description) : undefined
  const object = words ? undefined : tool.startsWith('mcp__') && kind === 'other' ? serviceOf(tool) : (objectOf(tool, input) ?? (kind === 'other' && tool !== 'ToolSearch' ? clean(tool) : undefined))
  return { id, kind, text: words ?? (isDone ? done : now), ...(object ? { object } : {}), isDone }
}
