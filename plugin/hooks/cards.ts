type Input = Record<string, unknown>

/** A question that the Claude app or Claude Code asks with a card of its own. No answer from the phone settles it. */
export type Card = {
  tool: string
  input: Input
  /** It offers to remember the yes. */
  isKept?: boolean
}

/**
 * Tools of the desktop app that open such a card while they run: the session looks busy meanwhile.
 * Only the app's own servers. The same name elsewhere can be a call that simply takes long.
 */
export const CARD_TOOLS =
  /^(mcp__(ccd_\w+|Claude_Browser|computer-use|claude-in-chrome|mcp-registry|remote-devices)__(\w+_)?(request_\w+|suggest_\w+|change_directory|start_session|delete_session|move_to_cloud|switch_browser)|Suggest(PluginInstall|Skills))$/

const NAMES: readonly [tool: RegExp, name: string][] = [
  [/__(request|change)_directory$/, 'klasör izni'],
  [/__request_keep_awake$/, 'Mac\'i uyanık tutma izni'],
  [/__start_session$/, 'yeni sohbet önerisi'],
  [/__delete_session$/, 'sohbet silme onayı'],
  [/__move_to_cloud$/, 'sohbeti buluta taşıma onayı'],
  [/__switch_browser$/, 'tarayıcı bağlantısı'],
  [/^Suggest|__suggest_/, 'ekleme önerisi'],
  [/^mcp__(Claude_Browser|claude-in-chrome)__/, 'tarayıcı izni'],
  [/^mcp__computer-use__/, 'Mac\'i kullanma izni'],
  [/^mcp__.*simulator/i, 'iOS Simulator'],
]

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i

/** The id of the simulator that a call names. People know it by its name. */
export const deviceId = (input: Input) => [input.device, input.udid].find((id): id is string => typeof id === 'string' && UUID.test(id))

const short = (words: string, most: number) => (words.length > most ? `${words.slice(0, most - 1)}…` : words)

/** What the card is about: the tool, and the device, site or folder that it names. */
function nameOf({ tool, input }: Card): string {
  const [, server, action] = /^mcp__(.+?)__(.+)$/.exec(tool) ?? []
  const name = NAMES.find(([pattern]) => pattern.test(tool))?.[1] ?? [server ?? tool, action].filter(Boolean).join(', ').replace(/_/g, ' ')
  const about = [input.device, input.udid, input.url, input.path, input.app].find((v): v is string => typeof v === 'string' && v.trim() !== '' && !UUID.test(v))
  return about ? `${name}, “${short(about.trim(), 60)}”` : name
}

/** The tool's own words about why it asks. */
function reasonOf({ input }: Card): string {
  const words = [input.reason, input.title].find((v): v is string => typeof v === 'string' && v.trim() !== '')
  return words ? ` “${short(words.replace(/\s+/g, ' ').trim(), 80)}”` : ''
}

/**
 * The line about a card on the Mac. `allowed`: the phone was asked first, but its yes had no effect.
 * `known`: that was so the last time, so it is not asked again. `running`: the tool itself opened the card.
 */
export function cardNote(card: Card, how: 'allowed' | 'known' | 'running', isTerminal = false): string {
  const asker = isTerminal ? 'Claude Code' : 'Claude uygulaması'
  const what = nameOf(card)
  const line = {
    allowed: `Onayın ulaştı ama bu kartı ${asker} kendisi soruyor: ${what}.`,
    known: `Bu kartı ${asker} kendisi soruyor, telefondan onaylanamıyor: ${what}.`,
    running: `Mac'inde bir onay kartı açık: ${what}.${reasonOf(card)}`,
  }[how]
  const hint = card.isKept ? ' Orada bir kez “Always allow” seçersen bir daha sormaz.' : ''
  return `${line} Mac'inde cevaplanana kadar bekliyorum.${hint}`
}

/** The card for a simulator offers to remember the yes, although Claude Code suggests no rule for it. */
export const offersToKeep = (tool: string, suggestions: readonly unknown[] = []) => suggestions.length > 0 || /^mcp__.*simulator/i.test(tool)
