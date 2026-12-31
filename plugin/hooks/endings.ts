import { tx } from './language'

const DAYS = ['Pazar', 'Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi']
const MONTHS = ['Ocak', 'Şubat', 'Mart', 'Nisan', 'Mayıs', 'Haziran', 'Temmuz', 'Ağustos', 'Eylül', 'Ekim', 'Kasım', 'Aralık']
const DAY_MS = 86_400_000

/** One line at the end of a turn that brought no answer. */
export const stoppedOnMac = () => tx('Stopped on your Mac.', 'Mac\'te durduruldu.')
export const refused = () => tx('Claude didn\'t answer this. Try putting it another way.', 'Claude buna cevap vermedi. Başka türlü yazabilirsin.')
export const finished = () => tx('Done.', 'İş bitti.')
export const notTaken = () => tx('This message didn\'t get through to Claude.', 'Bu mesaj Claude\'a verilemedi.')

const FAILED: Record<string, readonly [english: string, turkish: string]> = {
  overloaded: ['Claude can\'t respond right now, so the work isn\'t finished. Write “continue” in a little while.', 'Claude şu an yanıt veremiyor, iş yarım kaldı. Biraz sonra “devam et” yaz.'],
  authentication_failed: ['Claude needs you to sign in again on your Mac.', 'Claude\'un Mac\'te yeniden giriş yapmana ihtiyacı var.'],
  billing_error: ['There\'s a problem with your Claude account. Take a look at it on your Mac.', 'Claude hesabında bir sorun var. Mac\'te hesabına bak.'],
  model_not_found: ['The selected model isn\'t available. Choose another one on your Mac.', 'Seçili model kullanılamıyor. Mac\'te başka bir model seç.'],
  max_output_tokens: ['The answer got too long and was cut off. Write “continue” for the rest.', 'Cevap çok uzadı ve yarım kaldı. Devamı için “devam et” yaz.'],
  other: ['Something went wrong, so the work isn\'t finished. You can write “continue”.', 'Bir hata oldu, iş yarım kaldı. “devam et” yazabilirsin.'],
}
const SAME_AS: Record<string, string> = {
  server_error: 'overloaded',
  oauth_org_not_allowed: 'authentication_failed',
  cloud_credential_error: 'authentication_failed',
  account_on_hold: 'billing_error',
  verification_required: 'billing_error',
}

/** A turn that an API error or a usage limit ended. `until`: when the limit ends, if anybody knows. */
export function failedNote(kind: string, until?: number, now = Date.now()): string {
  if (kind !== 'rate_limit') return tx(...(FAILED[SAME_AS[kind] ?? kind] ?? FAILED.other!))
  if (until === undefined) return tx('You\'ve reached your usage limit. Write again once it resets.', 'Kullanım sınırı doldu. Açılınca yeniden yaz.')
  const moment = momentOf(until, now)
  return tx(`You've reached your usage limit. It resets ${moment}, and Claude will read your messages then.`, `Kullanım sınırı doldu, ${moment} açılacak. Yazdıklarını o zaman okur.`)
}

/** "15.00'te", "Cuma 09.00'da", or with a date when the name of the day could mean today. "at 3:00 PM", "on Friday at 9:00 AM". */
export function momentOf(until: number, now = Date.now()): string {
  const [then, today] = [new Date(until), new Date(now)]
  const isToday = then.toDateString() === today.toDateString()
  const daysOff = Math.round((new Date(then).setHours(12, 0, 0, 0) - new Date(today).setHours(12, 0, 0, 0)) / DAY_MS)
  return tx(english(then, isToday, daysOff < 7), turkish(then, isToday, daysOff < 7))
}

function english(then: Date, isToday: boolean, isThisWeek: boolean): string {
  const words = (options: Intl.DateTimeFormatOptions) => then.toLocaleString('en-US', options).replace(/\s/g, ' ')
  const time = `at ${words({ hour: 'numeric', minute: '2-digit' })}`
  return isToday ? time : `on ${words(isThisWeek ? { weekday: 'long' } : { month: 'long', day: 'numeric' })} ${time}`
}

function turkish(then: Date, isToday: boolean, isThisWeek: boolean): string {
  const [h, m] = [then.getHours(), then.getMinutes()]
  // The ending follows the number that is said last.
  const last = m || h
  const ones = ['da', 'de', 'de', 'te', 'te', 'te', 'da', 'de', 'de', 'da']
  const tens = ['da', 'da', 'de', 'da', 'ta', 'de']
  const two = (n: number) => String(n).padStart(2, '0')
  const time = `${two(h)}.${two(m)}'${last % 10 ? ones[last % 10] : tens[last / 10]}`
  if (isToday) return time
  return `${isThisWeek ? DAYS[then.getDay()] : `${then.getDate()} ${MONTHS[then.getMonth()]}`} ${time}`
}

const indexOf = (names: readonly string[], word = '') => names.findIndex(name => word.toLowerCase().startsWith(name))
const EN_MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec']
const EN_DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat']

/** Just over a moment ago: the limit has ended, it does not come back tomorrow. */
const JUST_NOW_MS = 10 * 60_000

/** When a usage limit ends, by the words of Claude Code: "resets 3pm", "resets Jan 3, 3pm". Undefined when they name no hour. */
export function limitEnd(details: string, now = Date.now()): number | undefined {
  const seconds = /limit reached\|(\d{10})\b/.exec(details)?.[1]
  if (seconds !== undefined) return Number(seconds) * 1_000
  const after = /\bresets?\b(?: at| on)?\s*(.*)/i.exec(details)?.[1]
  if (after === undefined) return undefined

  const named = /^([a-z]{3,9})\.? (\d{1,2})\b(?!:|\s*[ap]m)|^(\d{1,2}) ([a-z]{3,9})\b/i.exec(after)
  const month = indexOf(EN_MONTHS, named?.[1] ?? named?.[4])
  const weekday = named ? -1 : indexOf(EN_DAYS, /^[a-z]{3,9}/i.exec(after)?.[0])
  const rest = month >= 0 ? after.slice(named![0].length) : weekday >= 0 ? after.replace(/^[a-z]+/i, '') : after

  const [, hour, minute = '00', half] = /^(?:,|\s|at\b)*(\d{1,2})(?::(\d{2}))?\s*([ap]m)?\b/i.exec(rest) ?? []
  if (hour === undefined || (half === undefined && !rest.includes(`${hour}:${minute}`))) return undefined
  const h = half ? (Number(hour) % 12) + (half.toLowerCase() === 'pm' ? 12 : 0) : Number(hour)
  if (h > 23 || Number(minute) > 59) return undefined

  const end = new Date(now)
  end.setHours(h, Number(minute), 0, 0)
  if (month >= 0) {
    end.setMonth(month, Number(named?.[2] ?? named?.[3]))
    if (end.getTime() < now - DAY_MS) end.setFullYear(end.getFullYear() + 1)
  } else if (weekday >= 0) {
    end.setDate(end.getDate() + ((weekday - end.getDay() + 7) % 7))
    if (end.getTime() < now - JUST_NOW_MS) end.setDate(end.getDate() + 7)
  } else if (end.getTime() < now - JUST_NOW_MS) end.setDate(end.getDate() + 1)
  return end.getTime()
}
