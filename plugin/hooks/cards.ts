import type { Draft, Outcome } from './era'
import { tx } from './language'

type Input = Record<string, unknown>

/** A question that the Claude app or Claude Code asks with a card of its own. No answer from the phone can grant it. */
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

const NAMES: readonly [tool: RegExp, english: string, turkish: string][] = [
  [/__(request|change)_directory$/, 'access to a folder', 'klasör izni'],
  [/__request_keep_awake$/, 'permission to keep the Mac awake', 'Mac\'i uyanık tutma izni'],
  [/__start_session$/, 'a suggested new chat', 'yeni sohbet önerisi'],
  [/__delete_session$/, 'approval to delete a chat', 'sohbet silme onayı'],
  [/__move_to_cloud$/, 'approval to move the chat to the cloud', 'sohbeti buluta taşıma onayı'],
  [/__switch_browser$/, 'connecting a browser', 'tarayıcı bağlantısı'],
  [/^Suggest|__suggest_/, 'something to add', 'ekleme önerisi'],
  [/^mcp__(Claude_Browser|claude-in-chrome)__/, 'browser permission', 'tarayıcı izni'],
  [/^mcp__computer-use__/, 'permission to use the Mac', 'Mac\'i kullanma izni'],
  [/^mcp__.*simulator/i, 'iOS Simulator', 'iOS Simulator'],
]

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i

/** The id of the simulator that a call names. People know it by its name. */
export const deviceId = (input: Input) => [input.device, input.udid].find((id): id is string => typeof id === 'string' && UUID.test(id))

const short = (words: string, most: number) => (words.length > most ? `${words.slice(0, most - 1)}…` : words)

/** What the card is about: the tool, and the device, site or folder that it names. */
function nameOf({ tool, input }: Card): string {
  const [, server, action] = /^mcp__(.+?)__(.+)$/.exec(tool) ?? []
  const known = NAMES.find(([pattern]) => pattern.test(tool))
  const name = known ? tx(known[1], known[2]) : [server ?? tool, action].filter(Boolean).join(', ').replace(/_/g, ' ')
  const about = [input.device, input.udid, input.url, input.path, input.app].find((v): v is string => typeof v === 'string' && v.trim() !== '' && !UUID.test(v))
  return about ? `${name}, “${short(about.trim(), 60)}”` : name
}

/** The tool's own words about why it asks. */
function reasonOf({ input }: Card): string {
  const words = [input.reason, input.title].find((v): v is string => typeof v === 'string' && v.trim() !== '')
  return words ? ` “${short(words.replace(/\s+/g, ' ').trim(), 80)}”` : ''
}

/**
 * `allowed`: the phone was asked first, but its yes had no effect. `known`: that was so the last time.
 * `running`: the tool itself opened the card. `probable`: nobody has seen one, but the call hangs as if there were one.
 */
export type CardStage = 'allowed' | 'known' | 'running' | 'probable'

const LOOK = '1'
const WITHOUT = '2'

/** A suggested new chat holds nothing back: a no means "do it here, or leave it". */
export const isOffer = (tool: string) => /__start_session$/.test(tool)

/** Rings about a card on the Mac. The words must not promise that the phone can settle it. */
export function cardDraft(card: Card, stage: CardStage, isTerminal = false): Draft {
  const asker = isTerminal ? 'Claude Code' : tx('the Claude app', 'Claude uygulaması')
  const what = nameOf(card)
  const lines = {
    allowed: tx(`Your approval arrived, but ${asker} asks about this one itself on your Mac: ${what}.`, `Onayın ulaştı ama bu kartı ${asker} Mac'inde kendisi soruyor: ${what}.`),
    known: tx(`${asker[0]!.toUpperCase()}${asker.slice(1)} asks about this one itself on your Mac: ${what}.`, `Bu kartı ${asker} Mac'inde kendisi soruyor: ${what}.`),
    running: tx(`A card is open on your Mac: ${what}.${reasonOf(card)}`, `Mac'inde bir onay kartı açık: ${what}.${reasonOf(card)}`),
    probable: tx(`This has been stuck for a while: ${what}. A card is probably open on your Mac.`, `Bir süredir ilerlemiyor: ${what}. Mac'inde büyük olasılıkla bir onay kartı açık.`),
  }
  const hint = card.isKept ? tx(' If you choose “Always allow” there, it won\'t ask again.', ' Orada “Always allow” seçersen bir daha sormaz.') : ''
  return {
    kind: 'call',
    title: tx('A card is waiting on your Mac', 'Mac\'inde bir kart bekliyor'),
    summary: `${lines[stage]} ${tx('You can\'t answer it from here.', 'Buradan cevaplanamıyor.')}${hint}`,
    prompt: isOffer(card.tool)
      ? tx('Will you look at your Mac, or should I go on here without a new chat?', 'Mac\'ine bakacak mısın, yoksa yeni sohbet açmadan devam edeyim mi?')
      : tx('Will you look at your Mac, or should I go on without it?', 'Mac\'ine bakacak mısın, yoksa onsuz devam edeyim mi?'),
    choices: [
      { id: LOOK, label: tx('I\'ll look', 'Bakacağım') },
      { id: WITHOUT, label: tx('Go on without it', 'Onsuz devam et') },
    ],
    risk: 'low',
  }
}

/** The user will look at the Mac, so the card stays. Every other answer lets Claude go on without it. */
export const willLook = ({ verdict, choiceId, text }: Outcome) =>
  verdict === 'allow' || (choiceId !== undefined ? choiceId === LOOK : verdict !== 'deny' && !text?.trim())

/** The card for a simulator offers to remember the yes, although Claude Code suggests no rule for it. */
export const offersToKeep = (tool: string, suggestions: readonly unknown[] = []) => suggestions.length > 0 || /^mcp__.*simulator/i.test(tool)
