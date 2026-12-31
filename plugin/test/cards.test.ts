import { describe, expect, test } from 'claude-code/testing'

import { CARD_TOOLS, cardDraft, deviceId, offersToKeep } from '../hooks/cards'
import type { Outcome } from '../hooks/era'
import { withoutCard } from '../hooks/words'
import { inEnglish } from './speaking'

const SIMULATOR = 'mcp__Claude_Code_iOS_Simulator__control'
const DEVICE = 'C0B2358D-35B9-4858-91A0-EB2F7CC01E06'

const FOLDER = 'mcp__ccd_directory__request_directory'
const said = (...given: Parameters<typeof cardDraft>) => cardDraft(...given).summary

describe('a card that only the Mac can answer', () => {
  const card = { tool: SIMULATOR, input: { action: 'attach', device: 'Era Ses' }, isKept: true }

  test('says what waits, and never that the phone can allow it', () => {
    expect(said(card, 'allowed')).toBe(
      "Onayın ulaştı ama bu kartı Claude uygulaması Mac'inde kendisi soruyor: iOS Simulator, “Era Ses”. Buradan cevaplanamıyor. Orada “Always allow” seçersen bir daha sormaz.",
    )
    expect(said({ tool: 'mcp__my_bank__pay_now', input: {} }, 'known', true)).toBe("Bu kartı Claude Code Mac'inde kendisi soruyor: my bank, pay now. Buradan cevaplanamıyor.")
    expect(said({ tool: FOLDER, input: { path: '/Users/a/Fotograflar', reason: 'Resimler\norada' } }, 'running')).toBe(
      "Mac'inde bir onay kartı açık: klasör izni, “/Users/a/Fotograflar”. “Resimler orada” Buradan cevaplanamıyor.",
    )
    expect(said(card, 'probable')).toContain('büyük olasılıkla')
    expect(cardDraft(card, 'allowed')).toMatchObject({ kind: 'call', choices: [{ label: 'Bakacağım' }, { label: 'Onsuz devam et' }] })
  })

  test('in English', inEnglish(() => {
    expect(said({ tool: 'mcp__my_bank__pay_now', input: {} }, 'known', true)).toBe("Claude Code asks about this one itself on your Mac: my bank, pay now. You can't answer it from here.")
    expect(cardDraft(card, 'running').choices?.map(({ label }) => label)).toEqual(["I'll look", 'Go on without it'])
  }))

  test('has no number in place of a name', () => {
    expect(deviceId({ action: 'attach', udid: DEVICE })).toBe(DEVICE)
    expect(deviceId({ device: 'Era Duo' })).toBe(undefined)
    expect(said({ tool: SIMULATOR, input: { device: DEVICE } }, 'allowed')).not.toContain('C0B2')
  })

  test('is short enough to be read aloud', () => {
    const long = 'x'.repeat(500)
    expect(said({ tool: 'mcp__computer-use__request_access', input: { url: long, reason: long }, isKept: true }, 'running').length).toBeLessThan(350)
  })

  const answers: [string, Outcome, string | undefined][] = [
    ["I'll look", { verdict: 'answer', choiceId: '1', spoken: false }, undefined],
    ['go on', { verdict: 'answer', choiceId: '2', spoken: false }, 'Nothing was allowed'],
    ['no', { verdict: 'deny', spoken: true }, 'Nothing was allowed'],
    ['an instruction', { verdict: 'instruct', text: 'başka klasör kullan', spoken: false }, 'başka klasör kullan'],
  ]
  for (const [name, outcome, words] of answers) {
    test(`answered with ${name}`, () => (words ? expect(withoutCard(FOLDER, outcome)).toContain(words) : expect(withoutCard(FOLDER, outcome)).toBe(undefined)))
  }

  test('given up for a simulator, closes every other way to it', () => {
    expect(withoutCard(SIMULATOR, { verdict: 'deny', spoken: false }, 'Era Ses')).toContain('not with simctl')
  })

  test('for a new chat, a no means here or not at all', () => {
    expect(withoutCard('mcp__ccd_session__start_session', { verdict: 'deny', spoken: false })).toContain('do it here')
    expect(cardDraft({ tool: 'mcp__ccd_session__start_session', input: {} }, 'running').prompt).toContain('yeni sohbet açmadan')
  })

  test('mentions “Always allow” only where it stands', () => {
    expect(offersToKeep(SIMULATOR)).toBe(true)
    expect(offersToKeep('Bash', [{}])).toBe(true)
    expect(offersToKeep('mcp__computer-use__request_access', [])).toBe(false)
  })
})

describe('tools that open a card while they run', () => {
  for (const tool of [
    'mcp__ccd_directory__request_directory', 'mcp__ccd_directory__change_directory', 'mcp__Claude_Browser__request_access', 'mcp__computer-use__request_access',
    'mcp__computer-use__request_full_control', 'mcp__ccd_host__request_keep_awake', 'mcp__ccd_session__start_session', 'mcp__mcp-registry__suggest_connectors',
    'mcp__remote-devices__computer_request_access', 'SuggestPluginInstall', 'SuggestSkills',
  ]) test(tool, () => expect(CARD_TOOLS.test(tool)).toBe(true))

  for (const tool of ['Bash', SIMULATOR, 'mcp__Claude_Browser__navigate', 'mcp__computer-use__screenshot', 'mcp__github__request_review', 'mcp__callme__call_user', 'mcp__ccd_session__read_widget_context']) {
    test(`not ${tool}`, () => expect(CARD_TOOLS.test(tool)).toBe(false))
  }
})
