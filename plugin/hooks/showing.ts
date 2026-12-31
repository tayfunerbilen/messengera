import type { Commands } from './era'

type Input = Record<string, unknown>

/** A simulator or a page of this Mac that this session has touched. `isSure`: something was started there, not only built for it or looked at. */
export type Seen = Pick<Commands['live'][0], 'simulators' | 'url' | 'app' | 'isSure'>

const text = (value: unknown) => (typeof value === 'string' ? value.trim() : '')
const bare = (word: string) => word.replace(/^(["'])(.*)\1$/, '$2')

const UUIDS = /\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b/gi
const BUNDLE_ID = /^[\w-]+(\.[\w-]+)+$/
const WORD = String.raw`"[^"\n]*"|'[^'\n]*'|[^\s;&|"']+`
const SIMCTL = new RegExp(String.raw`\bsimctl\s+(boot|install|launch)\s+(?:--?\S+\s+)*(${WORD})(?:[ \t]+(${WORD}))?`, 'g')
const DESTINATION = new RegExp(String.raw`\s-destination[\s=]+(${WORD})`, 'g')

/** `SIM=… ; xcrun simctl boot $SIM`: Claude likes to write it so. */
function resolved(command: string) {
  const known = new Map([...command.matchAll(new RegExp(String.raw`(?:^|[\s;&(])([A-Za-z_]\w*)=(${WORD})`, 'g'))].map(([, name, value]) => [name, bare(value ?? '')]))
  return command.replace(/\$\{?([A-Za-z_]\w*)\}?/g, (all, name: string) => known.get(name) ?? all)
}

function seenInCommand(given: string): Seen | undefined {
  const command = resolved(given)
  const started = [...command.matchAll(SIMCTL)].map(([, action, device, app]) => ({ device: bare(device ?? ''), app: action === 'launch' ? bare(app ?? '') : '' })).filter(({ device }) => !device.includes('$'))
  const last = started.at(-1)
  if (last) return { simulators: started.map(({ device }) => device), isSure: true, ...(BUNDLE_ID.test(last.app) && { app: last.app }) }
  if (!/\bxcodebuild\b/.test(command) || /\btest(-without-building)?\b/.test(command)) return undefined
  const built = [...command.matchAll(DESTINATION)].flatMap(([, place]) => {
    const parts = new Map(bare(place ?? '').split(',').map(part => [part.split('=')[0]?.trim(), part.slice(part.indexOf('=') + 1).trim()]))
    const isOther = parts.has('platform') && !/simulator/i.test(parts.get('platform') ?? '')
    const device = parts.get('id') ?? parts.get('name')
    return isOther || !device || device.includes('$') ? [] : [device]
  })
  return built.length > 0 ? { simulators: built, isSure: false } : undefined
}

/** The address when this Mac serves it itself. What may be shown of that the service decides. */
function localPage(given: string): string | undefined {
  try {
    const url = new URL(given.includes('://') ? given : `http://${given}`)
    const isLocal = ['localhost', '127.0.0.1', '[::1]', '0.0.0.0'].includes(url.hostname) || url.hostname.endsWith('.localhost')
    return isLocal && /^https?:$/.test(url.protocol) ? url.href : undefined
  } catch {
    return undefined
  }
}

const page = (url: string | undefined, isSure: boolean): Seen | undefined => (url ? { simulators: [], url, isSure } : undefined)

/** The tools of a browser. A server that the session has started is its own work; where it only goes to may be anything. */
function seenInBrowser(tool: string, input: Input, response: unknown): Seen | undefined {
  if (tool === 'preview_start') {
    const answer = JSON.stringify(response ?? '').replaceAll('\\', '')
    if (/"navOk"\s*:\s*false/.test(answer)) return undefined
    if (text(input.url)) return page(localPage(text(input.url)), false)
    const port = /"port"\s*:\s*(\d+)/.exec(answer)?.[1]
    return page(port && localPage(`localhost:${port}`), true)
  }
  const places = tool === 'browser_batch' && Array.isArray(input.actions) ? (input.actions as { name?: unknown; input?: Input }[]).filter(({ name }) => name === 'navigate').map(action => action.input?.url) : [input.url]
  return page(places.map(url => localPage(text(url))).findLast(Boolean), false)
}

/** What a finished tool call tells about the simulator or the page that the session works with. Undefined when it is not plain: another session's must never be taken for it. */
export function seenIn(tool: string, input: Input, response: unknown): Seen | undefined {
  if (tool === 'Bash') return /simctl|xcodebuild/.test(text(input.command)) ? seenInCommand(text(input.command)) : undefined
  const browser = /^mcp__.*(?:browser|chrome|playwright).*__(preview_start|browser_batch|(?:browser_)?navigate)$/i.exec(tool)?.[1]
  if (browser) return seenInBrowser(browser, input, response)
  if (!/^mcp__(.*simulator.*__control|callme__simulator)$/i.test(tool) || !['attach', 'boot', 'launch'].includes(text(input.action))) return undefined
  let device = text(input.udid) || text(input.device)
  if (!device) {
    const named = new Set((JSON.stringify(response ?? '').match(UUIDS) ?? []).map(id => id.toUpperCase()))
    if (named.size !== 1) return undefined
    device = [...named][0] ?? ''
  }
  const app = text(input.bundle_id)
  return { simulators: [device], isSure: true, ...(app && { app }) }
}
