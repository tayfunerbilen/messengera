import { describe, expect, test } from 'claude-code/testing'

import { CARD_TOOLS, cardNote, deviceId, offersToKeep } from '../hooks/cards'
import { inEnglish } from './speaking'

const SIMULATOR = 'mcp__Claude_Code_iOS_Simulator__control'
const DEVICE = 'C0B2358D-35B9-4858-91A0-EB2F7CC01E06'

describe('a card that only the Mac can answer', () => {
  test('after a yes on the phone names tool and device', () => {
    const card = { tool: SIMULATOR, input: { action: 'attach', device: 'Era Ses' }, isKept: true }
    expect(cardNote(card, 'allowed')).toBe(
      "Onayın ulaştı ama bu kartı Claude uygulaması kendisi soruyor: iOS Simulator, “Era Ses”. Mac'inde cevaplanana kadar bekliyorum. Orada bir kez “Always allow” seçersen bir daha sormaz.",
    )
    expect(cardNote({ ...card, isKept: false }, 'known')).toBe(
      "Bu kartı Claude uygulaması kendisi soruyor, telefondan onaylanamıyor: iOS Simulator, “Era Ses”. Mac'inde cevaplanana kadar bekliyorum.",
    )
    expect(cardNote({ tool: 'mcp__my_bank__pay_now', input: {} }, 'allowed', true)).toBe(
      "Onayın ulaştı ama bu kartı Claude Code kendisi soruyor: my bank, pay now. Mac'inde cevaplanana kadar bekliyorum.",
    )
  })

  test('in English', inEnglish(() => {
    const card = { tool: SIMULATOR, input: { action: 'attach', device: 'Era Ses' }, isKept: true }
    expect(cardNote(card, 'allowed')).toBe(
      "Your approval arrived, but the Claude app asks about this one itself on your Mac: iOS Simulator, “Era Ses”. I'm waiting for you to answer it there. Choose “Always allow” there and it won't ask again.",
    )
    expect(cardNote({ tool: 'mcp__my_bank__pay_now', input: {} }, 'known', true)).toBe(
      "You can't approve this one from your phone, because Claude Code asks about it on your Mac: my bank, pay now. I'm waiting for you to answer it there.",
    )
    expect(cardNote({ tool: 'mcp__ccd_directory__request_directory', input: { path: '/Users/a/Photos' } }, 'running')).toBe(
      "Approval needed on your Mac: access to a folder, “/Users/a/Photos”. I'm waiting for you to answer it there.",
    )
    const long = 'x'.repeat(500)
    expect(cardNote({ tool: 'mcp__computer-use__request_access', input: { url: long, reason: long }, isKept: true }, 'running').length).toBeLessThan(300)
  }))

  test('has no number in place of a name', () => {
    expect(deviceId({ action: 'attach', udid: DEVICE })).toBe(DEVICE)
    expect(deviceId({ device: 'Era Duo' })).toBe(undefined)
    expect(cardNote({ tool: SIMULATOR, input: { device: DEVICE } }, 'allowed')).not.toContain('C0B2')
  })

  test('that a tool opened comes with its own words', () => {
    expect(cardNote({ tool: 'mcp__ccd_directory__request_directory', input: { path: '/Users/a/Fotograflar', reason: 'Resimler\norada' } }, 'running')).toBe(
      "Mac'inde bir onay kartı açık: klasör izni, “/Users/a/Fotograflar”. “Resimler orada” Mac'inde cevaplanana kadar bekliyorum.",
    )
  })

  test('fits into one line of the chat', () => {
    const long = 'x'.repeat(500)
    expect(cardNote({ tool: 'mcp__computer-use__request_access', input: { url: long, reason: long }, isKept: true }, 'running').length).toBeLessThan(300)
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
