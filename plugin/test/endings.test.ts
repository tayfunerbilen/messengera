import { describe, expect, test } from 'claude-code/testing'

import { failedNote, finished, limitEnd, momentOf, notTaken, refused, stoppedOnMac } from '../hooks/endings'
import { openQuestion } from '../hooks/requests'
import { inEnglish } from './speaking'

/** A Wednesday, at noon. */
const NOW = new Date(2026, 11, 30, 12, 0).getTime()
const at = (month: number, day: number, h: number, m = 0, year = 2026) => new Date(year, month - 1, day, h, m).getTime()

const lines: [kind: string, line: string][] = [
  ['overloaded', 'Claude şu an yanıt veremiyor, iş yarım kaldı. Biraz sonra “devam et” yaz.'],
  ['server_error', 'Claude şu an yanıt veremiyor, iş yarım kaldı. Biraz sonra “devam et” yaz.'],
  ['authentication_failed', 'Claude\'un Mac\'te yeniden giriş yapmana ihtiyacı var.'],
  ['oauth_org_not_allowed', 'Claude\'un Mac\'te yeniden giriş yapmana ihtiyacı var.'],
  ['cloud_credential_error', 'Claude\'un Mac\'te yeniden giriş yapmana ihtiyacı var.'],
  ['billing_error', 'Claude hesabında bir sorun var. Mac\'te hesabına bak.'],
  ['account_on_hold', 'Claude hesabında bir sorun var. Mac\'te hesabına bak.'],
  ['verification_required', 'Claude hesabında bir sorun var. Mac\'te hesabına bak.'],
  ['model_not_found', 'Seçili model kullanılamıyor. Mac\'te başka bir model seç.'],
  ['max_output_tokens', 'Cevap çok uzadı ve yarım kaldı. Devamı için “devam et” yaz.'],
  ['invalid_request', 'Bir hata oldu, iş yarım kaldı. “devam et” yazabilirsin.'],
  ['unknown', 'Bir hata oldu, iş yarım kaldı. “devam et” yazabilirsin.'],
  ['something_new', 'Bir hata oldu, iş yarım kaldı. “devam et” yazabilirsin.'],
  ['rate_limit', 'Kullanım sınırı doldu. Açılınca yeniden yaz.'],
]

describe('the line at the end of a turn that failed', () => {
  for (const [kind, line] of lines) test(kind, () => expect(failedNote(kind, undefined, NOW)).toBe(line))

  test('a limit with a time', () => {
    expect(failedNote('rate_limit', at(12, 30, 15), NOW)).toBe('Kullanım sınırı doldu, 15.00\'te açılacak. Yazdıklarını o zaman okur.')
    expect(failedNote('rate_limit', at(1, 1, 9, 0, 2027), NOW)).toBe('Kullanım sınırı doldu, Cuma 09.00\'da açılacak. Yazdıklarını o zaman okur.')
  })

  test('no line is a question', () => {
    for (const line of [...lines.map(l => l[1]), finished(), refused(), stoppedOnMac()]) expect(openQuestion(line)).toBeUndefined()
  })
})

describe('a moment in words', () => {
  const hours = ['00.00\'da', '01.00\'de', '02.00\'de', '03.00\'te', '04.00\'te', '05.00\'te', '06.00\'da', '07.00\'de', '08.00\'de', '09.00\'da', '10.00\'da', '11.00\'de',
    '12.00\'de', '13.00\'te', '14.00\'te', '15.00\'te', '16.00\'da', '17.00\'de', '18.00\'de', '19.00\'da', '20.00\'de', '21.00\'de', '22.00\'de', '23.00\'te']
  test('every hour has its ending', () => hours.forEach((words, h) => expect(momentOf(at(12, 30, h), NOW)).toBe(words)))

  const minutes: [number, string][] = [[1, '15.01\'de'], [10, '15.10\'da'], [20, '15.20\'de'], [30, '15.30\'da'], [40, '15.40\'ta'], [45, '15.45\'te'], [50, '15.50\'de'], [59, '15.59\'da']]
  for (const [m, words] of minutes) test(words, () => expect(momentOf(at(12, 30, 15, m), NOW)).toBe(words))

  test('another day has its name, one that is far away its date', () => {
    expect(momentOf(at(12, 31, 3), NOW)).toBe('Perşembe 03.00\'te')
    expect(momentOf(at(1, 5, 15, 0, 2027), NOW)).toBe('Salı 15.00\'te')
    expect(momentOf(at(1, 6, 15, 0, 2027), NOW)).toBe('6 Ocak 15.00\'te')
  })
})

describe('the same in English', () => {
  test('a moment', inEnglish(() => {
    expect(momentOf(at(12, 30, 15), NOW)).toBe('at 3:00 PM')
    expect(momentOf(at(12, 30, 0, 5), NOW)).toBe('at 12:05 AM')
    expect(momentOf(at(1, 1, 9, 0, 2027), NOW)).toBe('on Friday at 9:00 AM')
    expect(momentOf(at(1, 6, 15, 30, 2027), NOW)).toBe('on January 6 at 3:30 PM')
  }))
  test('a limit', inEnglish(() => {
    expect(failedNote('rate_limit', at(12, 30, 15), NOW)).toBe('You\'ve reached your usage limit. It resets at 3:00 PM, and Claude will read your messages then.')
    expect(failedNote('rate_limit')).toBe('You\'ve reached your usage limit. Write again once it resets.')
  }))
  test('no line is a question, and none is left in Turkish', inEnglish(() => {
    for (const line of [...lines.map(([kind]) => failedNote(kind)), finished(), refused(), stoppedOnMac(), notTaken()]) {
      expect(openQuestion(line)).toBeUndefined()
      expect(line).not.toMatch(/[çğıöşüÇĞİÖŞÜ]/)
    }
  }))
})

describe('the end of a limit in the words of Claude Code', () => {
  const said: [words: string, end: number | undefined][] = [
    ['You\'ve hit your limit · resets 3pm (Europe/Istanbul)', at(12, 30, 15)],
    ['Your limit will reset at 12am', at(12, 31, 0)],
    ['5-hour limit reached ∙ resets 9:40pm', at(12, 30, 21, 40)],
    ['resets 18:30', at(12, 30, 18, 30)],
    ['resets 11:30am', at(12, 31, 11, 30)],
    ['resets 11:55am', at(12, 30, 11, 55)],
    ['Weekly limit reached ∙ resets Jan 3, 3pm', at(1, 3, 15, 0, 2027)],
    ['resets Jan 3 at 3:15pm (Europe/Istanbul)', at(1, 3, 15, 15, 2027)],
    ['resets Fri 9am', at(1, 1, 9, 0, 2027)],
    ['Claude AI usage limit reached|1798635600', 1_798_635_600_000],
    ['resets 3 Jan', undefined],
    ['resets in 3 hours', undefined],
    ['API Error: usage limit reached', undefined],
    ['', undefined],
  ]
  for (const [words, end] of said) test(words || 'nothing', () => expect(limitEnd(words, NOW)).toBe(end))
})
