import { describe, expect, mock, test } from 'claude-code/testing'

import { callDraft } from '../hooks/requests'
import { seenIn } from '../hooks/showing'
import { LIVE_UNKNOWN, rule, ruleForAgents, RULE_OFF } from '../hooks/words'

const A = 'E8E2879F-C698-484B-B7DD-2C625341F079'
const B = '11111111-2222-3333-4444-555555555555'
const CONTROL = 'mcp__Claude_Code_iOS_Simulator__control'
const PREVIEW = 'mcp__Claude_Browser__preview_start'

describe('the simulator or page that a session has touched', () => {
  const cases: [string, string, Record<string, unknown>, unknown, unknown][] = [
    ['boot', 'Bash', { command: `xcrun simctl boot ${A} && open -a Simulator` }, {}, { simulators: [A], isSure: true }],
    ['launch with options', 'Bash', { command: `xcrun simctl launch --terminate-running-process ${A} com.example.app 2>&1` }, {}, { simulators: [A], isSure: true, app: 'com.example.app' }],
    ['a variable', 'Bash', { command: `SIM="${A}"\nxcrun simctl install "$SIM" build/App.app\nxcrun simctl launch \${SIM} com.example.app` }, {}, { simulators: [A, A], isSure: true, app: 'com.example.app' }],
    ['a build', 'Bash', { command: "xcodebuild -scheme App -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0' build" }, {}, { simulators: ['iPhone 17 Pro'], isSure: false }],
    ['tests run elsewhere', 'Bash', { command: `xcodebuild test -scheme App -destination id=${A}` }, {}, undefined],
    ['a Mac app', 'Bash', { command: "xcodebuild -scheme App -destination 'platform=macOS,name=My Mac'" }, {}, undefined],
    ['a list is no use of them', 'Bash', { command: 'xcrun simctl list devices | grep Booted' }, { stdout: A }, undefined],
    ['an unknown variable', 'Bash', { command: 'xcrun simctl boot "$SIM"' }, {}, undefined],
    ['the simulator tool', CONTROL, { action: 'launch', device: A, bundle_id: 'com.example.app' }, {}, { simulators: [A], isSure: true, app: 'com.example.app' }],
    ['its answer', CONTROL, { action: 'attach' }, [{ type: 'text', text: `Attached to iPhone (${A})` }], { simulators: [A], isSure: true }],
    ['several in the answer', CONTROL, { action: 'attach' }, `${A} ${B}`, undefined],
    ['our own tool', 'mcp__callme__simulator', { action: 'launch', device: 'Era Ses', udid: A, bundle_id: 'com.example.app' }, {}, { simulators: [A], isSure: true, app: 'com.example.app' }],
    ['a tap', CONTROL, { action: 'tap', device: A }, {}, undefined],
    ['a dev server', PREVIEW, { name: 'web' }, [{ type: 'text', text: '{\n  "serverId": "x",\n  "port": 5173,\n  "name": "web"\n}\nServer started on port 5173. Opened tab "seed" at http://localhost:5173' }], { simulators: [], url: 'http://localhost:5173/', isSure: true }],
    ['one that did not start', PREVIEW, { name: 'web' }, 'The dev server exited during startup on port 5173', undefined],
    ['a page opened there', PREVIEW, { url: 'http://localhost:3000/shop?a=1' }, [{ type: 'text', text: '{"serverId":"x","navOk":true}' }], { simulators: [], url: 'http://localhost:3000/shop?a=1', isSure: false }],
    ['a site of somebody else', PREVIEW, { url: 'https://example.com/localhost:3000' }, [{ type: 'text', text: '{"navOk":true}' }], undefined],
    ['going to a local page', 'mcp__claude-in-chrome__navigate', { url: 'localhost:3000' }, {}, { simulators: [], url: 'http://localhost:3000/', isSure: false }],
    ['going back', 'mcp__Claude_Browser__navigate', { url: 'back' }, {}, undefined],
    ['going elsewhere', 'mcp__Claude_Browser__navigate', { url: 'http://localhost.example.com:3000' }, {}, undefined],
    ['several steps', 'mcp__Claude_Browser__browser_batch', { actions: [{ name: 'navigate', input: { url: '127.0.0.1:3000/a' } }, { name: 'computer', input: {} }] }, {}, { simulators: [], url: 'http://127.0.0.1:3000/a', isSure: false }],
  ]
  for (const [name, tool, input, response, seen] of cases) test(name, () => expect(seenIn(tool, input, response)).toEqual(seen as never))
})

test('Claude knows about it, and when no longer', () => {
  for (const text of [rule(), ruleForAgents(), RULE_OFF]) expect(text).toContain('mcp__callme__show_live')
  for (const text of [rule(), ruleForAgents(), RULE_OFF]) expect(text).toContain('mcp__callme__simulator')
  expect(callDraft({ summary: 'a', question: 'b?', live: true }, '/w').live).toBe(true)
  expect(callDraft({ summary: 'a', question: 'b?' }, '/w')).not.toHaveProperty('live')
})

describe('show_live', () => {
  const PAGE = { url: 'http://localhost:5173/' }
  const APP = { mac_app: '/work/build/Notes.app' } as const
  const cases: [string, { code: number; out: object }, string, (typeof PAGE | typeof APP)?][] = [
    ['ready', { code: 0, out: { state: 'ready', name: 'iPhone 17', isPossible: true } }, '“iPhone 17” can be shown live'],
    ['an old app', { code: 0, out: { state: 'ready', name: 'iPhone 17', isPossible: false } }, 'too old'],
    ['switched off', { code: 0, out: { state: 'off', name: 'iPhone 17', isPossible: true } }, 'switched off'],
    ['unknown', { code: 0, out: { state: 'unknown', isPossible: true } }, 'no simulator “iPhone”'],
    ['an old service', { code: 1, out: { error: 'Kullanım: era plugin session|activity' } }, LIVE_UNKNOWN],
    ['a page', { code: 0, out: { state: 'ready', name: 'localhost:5173', isPossible: true } }, '“localhost:5173” can be shown live', PAGE],
    ['a page without its server', { code: 0, out: { state: 'off', name: 'localhost:5173', isPossible: true } }, 'nothing answers there', PAGE],
    ['a page that is not of this Mac', { code: 0, out: { state: 'refused', isPossible: true } }, 'no page that this Mac serves itself', PAGE],
    ['a page without Chrome', { code: 0, out: { state: 'noTools', isPossible: true } }, 'Google Chrome', PAGE],
    ['a page and a service that only knows simulators', { code: 0, out: { state: 'unknown', isPossible: true } }, 'only knows simulators', PAGE],
    ['a Mac app', { code: 0, out: { state: 'ready', name: 'Notes', isPossible: true } }, '“Notes” can be shown live', APP],
    ['a Mac app that does not run', { code: 0, out: { state: 'off', name: 'Notes', isPossible: true } }, 'no open window', APP],
    ['an installed app', { code: 0, out: { state: 'refused', isPossible: true } }, 'Do not copy', APP],
    ['a Mac app without the permission', { code: 0, out: { state: 'noPermission', name: 'Notes', isPossible: true } }, 'Screen Recording', APP],
    ['a Mac app and an older service', { code: 0, out: { state: 'unknown', isPossible: true } }, 'older than this plugin', APP],
  ]
  for (const [name, { code, out }, words, page] of cases) {
    test(name, async ($, on) => {
      let given: unknown
      mock.env(on, { HOME: '/Users/a' })
      mock.clock(on)
      on('fs.exists', () => ({ value: true }))
      on('ui.log', () => ({ value: undefined }))
      on('session.id', () => ({ value: 's1' }))
      on('session.cwd', () => ({ value: '/work' }))
      on('process.spawn', async function* (_, e) {
        given = JSON.parse(String(e.input))
        yield { stream: 'stdout', text: JSON.stringify(out) } as const
        return { value: { code } }
      })
      const ran = await $.tool.call({ tool: 'mcp__callme__show_live', ...(page ?? { simulator: 'iPhone', app: 'com.example.app' }) })
      expect(given).toEqual({ sessionId: 's1', cwd: '/work', isSure: true, ...(page ? { simulators: [], ...('url' in page ? page : { macApp: page.mac_app }) } : { simulators: ['iPhone'], app: 'com.example.app' }) })
      expect(JSON.stringify(ran).replaceAll('\\"', '"')).toContain(words)
    })
  }
})
