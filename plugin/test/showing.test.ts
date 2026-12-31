import { describe, expect, mock, test } from 'claude-code/testing'

import { callDraft } from '../hooks/requests'
import { seenIn } from '../hooks/showing'
import { LIVE_UNKNOWN, rule, ruleForAgents, RULE_OFF } from '../hooks/words'

const A = 'E8E2879F-C698-484B-B7DD-2C625341F079'
const B = '11111111-2222-3333-4444-555555555555'
const CONTROL = 'mcp__Claude_Code_iOS_Simulator__control'

describe('the simulator that a session has touched', () => {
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
    ['a tap', CONTROL, { action: 'tap', device: A }, {}, undefined],
  ]
  for (const [name, tool, input, response, seen] of cases) test(name, () => expect(seenIn(tool, input, response)).toEqual(seen as never))
})

test('Claude knows about it, and when no longer', () => {
  for (const text of [rule(), ruleForAgents(), RULE_OFF]) expect(text).toContain('mcp__callme__show_live')
  expect(callDraft({ summary: 'a', question: 'b?', live: true }, '/w').live).toBe(true)
  expect(callDraft({ summary: 'a', question: 'b?' }, '/w')).not.toHaveProperty('live')
})

describe('show_live', () => {
  const cases: [string, { code: number; out: object }, string][] = [
    ['ready', { code: 0, out: { state: 'ready', name: 'iPhone 17', isPossible: true } }, '“iPhone 17” can be shown live'],
    ['an old app', { code: 0, out: { state: 'ready', name: 'iPhone 17', isPossible: false } }, 'too old'],
    ['switched off', { code: 0, out: { state: 'off', name: 'iPhone 17', isPossible: true } }, 'switched off'],
    ['unknown', { code: 0, out: { state: 'unknown', isPossible: true } }, 'no simulator “iPhone”'],
    ['an old service', { code: 1, out: { error: 'Kullanım: era plugin session|activity' } }, LIVE_UNKNOWN],
  ]
  for (const [name, { code, out }, words] of cases) {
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
      const ran = await $.tool.call({ tool: 'mcp__callme__show_live', simulator: 'iPhone', app: 'com.example.app' })
      expect(given).toEqual({ sessionId: 's1', cwd: '/work', simulators: ['iPhone'], app: 'com.example.app', isSure: true })
      expect(JSON.stringify(ran).replaceAll('\\"', '"')).toContain(words)
    })
  }
})
