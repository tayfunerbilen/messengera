const DAYS = ['Pazar', 'Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi']
const MONTHS = ['Ocak', 'Şubat', 'Mart', 'Nisan', 'Mayıs', 'Haziran', 'Temmuz', 'Ağustos', 'Eylül', 'Ekim', 'Kasım', 'Aralık']
const DAY_MS = 86_400_000

/** One line at the end of a turn that brought no answer. */
export const STOPPED_ON_MAC = 'Mac\'te durduruldu.'
export const REFUSED = 'Claude buna cevap vermedi. Başka türlü yazabilirsin.'
export const FINISHED = 'İş bitti.'
export const NOT_TAKEN = 'Bu mesaj Claude\'a verilemedi.'

const FAILED: Record<string, string> = {
  overloaded: 'Claude şu an yanıt veremiyor, iş yarım kaldı. Biraz sonra “devam et” yaz.',
  authentication_failed: 'Claude\'un Mac\'te yeniden giriş yapmana ihtiyacı var.',
  billing_error: 'Claude hesabında bir sorun var. Mac\'te hesabına bak.',
  model_not_found: 'Seçili model kullanılamıyor. Mac\'te başka bir model seç.',
  max_output_tokens: 'Cevap çok uzadı ve yarım kaldı. Devamı için “devam et” yaz.',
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
  if (kind !== 'rate_limit') return FAILED[SAME_AS[kind] ?? kind] ?? 'Bir hata oldu, iş yarım kaldı. “devam et” yazabilirsin.'
  return until === undefined
    ? 'Kullanım sınırı doldu. Açılınca yeniden yaz.'
    : `Kullanım sınırı doldu, ${momentOf(until, now)} açılacak. Yazdıklarını o zaman okur.`
}

/** "15.00'te", "Cuma 09.00'da", or with a date when the name of the day could mean today. */
export function momentOf(until: number, now = Date.now()): string {
  const [then, today] = [new Date(until), new Date(now)]
  const [h, m] = [then.getHours(), then.getMinutes()]
  // The ending follows the number that is said last.
  const last = m || h
  const ones = ['da', 'de', 'de', 'te', 'te', 'te', 'da', 'de', 'de', 'da']
  const tens = ['da', 'da', 'de', 'da', 'ta', 'de']
  const two = (n: number) => String(n).padStart(2, '0')
  const time = `${two(h)}.${two(m)}'${last % 10 ? ones[last % 10] : tens[last / 10]}`
  if (then.toDateString() === today.toDateString()) return time
  const daysOff = Math.round((new Date(then).setHours(12, 0, 0, 0) - new Date(today).setHours(12, 0, 0, 0)) / DAY_MS)
  return `${daysOff < 7 ? DAYS[then.getDay()] : `${then.getDate()} ${MONTHS[then.getMonth()]}`} ${time}`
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
