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

/** Times are milliseconds since 1970 by the clock of the Mac. */
export type Activity = Details & { phase: Phase; since: number }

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

/** What belongs to commands, paths and addresses: signs, a number for a network, the name of a site, a port. */
const TECHNICAL = /[/\\~$`=|<>{}@]|\b\d{1,3}(\.\d{1,3}){3}\b|\b[\w-]+\.(com|net|org|io|dev|app|ai|co|me|tr)\b|:\d|\blocalhost\b/i
/** Letters and digits mixed in one long word are a key, not a word. */
const KEY = /(?=[\w-]*[a-z])(?=[\w-]*\d[\w-]*\d)[\w-]{12,}/i
const TURKISH = /[çğıöşüâîûÇĞİÖŞÜÂÎÛ]/
const ENGLISH = /\b(the|and|for|with|run|check|list|show|find|get|read|search|add|update|fix|install|build|create|to|of|from|into)\b/i

/** The description of a step as the phone may show it, or undefined: a lock screen is no place for a command or a path. */
function shown(description: unknown): string | undefined {
  if (typeof description !== 'string') return undefined
  const line = description.replace(/\s+/g, ' ').trim().replace(/[.\s]+$/, '')
  if (!line || TECHNICAL.test(line) || KEY.test(line) || line.split(' ').some(word => word.length > LONGEST_WORD)) return undefined
  if (!TURKISH.test(line) && ENGLISH.test(line)) return undefined
  if (line.length <= LONGEST) return line
  const head = line.slice(0, LONGEST)
  return `${head.slice(0, Math.max(head.lastIndexOf(' '), LONGEST - LONGEST_WORD)).replace(/[\s.,;:]+$/, '')}…`
}

const general = (tool: string) => GENERAL.find(([name]) => name.test(tool))?.[1] ?? 'Bir araç kullanıyor'

/** The line for the tools of one step. */
export function activityText(tools: readonly { name: string; input?: unknown }[]): { text: string; tool?: string } {
  for (const { name, input } of tools) {
    const description = isDescribed(name) ? shown((input as { description?: unknown } | undefined)?.description) : undefined
    if (description) return { text: `Şu an: ${description}`, tool: name }
  }
  const first = tools[0]?.name
  return first === undefined ? { text: THINKING } : { text: general(first), tool: first }
}
