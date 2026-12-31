import { expect, test } from 'claude-code/testing'

import { firstOf, language, languageIn, tx } from '../hooks/language'
import { inEnglish } from './speaking'

test('a text is in the language of the moment', async () => {
  const text = () => tx('Done.', 'Bitti.')
  expect(text()).toBe('Bitti.')
  await inEnglish(() => expect(text()).toBe('Done.'))()
  expect(language()).toBe('tr')
})

test('a service that names no language is from before there were two', () => {
  expect([undefined, 'tr', 'en', 'de'].map(languageIn)).toEqual(['tr', 'tr', 'en', 'en'])
})

test('of the languages of macOS the first known one counts', () => {
  const list = (...codes: string[]) => `(\n${codes.map(code => `    ${code.includes('-') ? `"${code}"` : code}`).join(',\n')}\n)\n`
  expect([list('tr-TR', 'en-TR'), list('en-US', 'tr-TR'), list('de-DE', 'tr'), list('fr'), ''].map(firstOf)).toEqual(['tr', 'en', 'tr', 'en', 'en'])
})
