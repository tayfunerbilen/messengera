import { describe, expect, test } from 'claude-code/testing'

import { activityText } from '../hooks/activity'
import { fromPhone, isSaidInCall, wroteWhileBusy } from '../hooks/words'
import { NOTES } from './notes'
import { inEnglish } from './speaking'

/** What the plugin has to say about each. The empty ones explain themselves. */
const MEANINGS: Record<keyof (typeof NOTES)['en'], string> = {
  addition: 'quotes an earlier message of the user',
  approved: 'This IS their approval',
  guidance: '',
  longVideo: 'The user sent a video',
  now: '',
  partly: 'not other risky steps',
  picture: 'look at each with Read',
  pictures: 'look at each with Read',
  refused: 'what was not approved',
  reply: 'quotes the message of yours',
  said: 'said in a call',
  unclear: '',
  undecided: '',
  video: 'The user sent a video',
  voice: 'a voice message',
}

describe('the texts of the service, word for word', () => {
  for (const [language, notes] of Object.entries(NOTES)) {
    for (const [name, note] of Object.entries(notes)) {
      test(`${language}: ${name}`, () => {
        const meaning = MEANINGS[name as keyof typeof MEANINGS]
        const [, ...explained] = fromPhone(note).split('\n')
        expect(explained).toHaveLength(meaning ? 1 : 0)
        if (meaning) expect(explained[0]).toContain(meaning)
        expect(isSaidInCall(note)).toBe(name === 'said')
        // Only what was read out and approved is an approval.
        expect(/my approval is only|onayım yalnızca/.test(wroteWhileBusy(note))).toBe(name === 'approved')
      })
    }
  }
  const doing = (description: string) => activityText([{ name: 'Bash', input: { command: 'x', description } }]).text
  test('en: the line that says what Claude does', inEnglish(() => expect(doing('Run the tests')).toBe(`${NOTES.en.now}Running the tests`)))
  test('tr: the line that says what Claude does', () => expect(doing('Testleri çalıştırır')).toBe(`${NOTES.tr.now}Testleri çalıştırır`))
})
