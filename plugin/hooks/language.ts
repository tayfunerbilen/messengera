import type { EngineInterface } from 'claude-code'

/** The phone decides which one it is, and the service passes that on. */
export type Language = 'en' | 'tr'

let current: Language = 'en'

export const language = () => current
export const speak = (now: Language) => void (current = now)

/** As Claude is told. */
export const languageName = () => (current === 'tr' ? 'Turkish' : 'English')

/**
 * A text in the language of this moment. Both stand side by side, so that nobody changes one and forgets the other.
 * Never in a constant: that would keep the language of the moment it was made.
 */
export const tx = (english: string, turkish: string) => (current === 'tr' ? turkish : english)

/** What the service says in its reply. One that names no language is from the time when there was only Turkish. */
export const languageIn = (said: string | undefined): Language => (said === undefined || said === 'tr' ? 'tr' : 'en')

/** Until the service has said it, and while it is down: that of the paired phone, which the service keeps in a file, or else that of macOS, as in Language.swift. */
export async function languageBefore($: EngineInterface, told: Language | undefined): Promise<Language> {
  const wanted = await $.env.get('ERA_LANGUAGE')
  if (wanted === 'en' || wanted === 'tr') return wanted
  const home = (await $.env.get('ERA_HOME')) || `${await $.env.get('HOME')}/.era`
  const kept = await $.process.run(['/bin/cat', `${home}/language`], { timeoutMs: 1_000 }).catch(() => undefined)
  const ofPhone = kept?.exitCode === 0 ? kept.stdout.trim() : undefined
  if (ofPhone === 'en' || ofPhone === 'tr') return ofPhone
  if (told) return told
  const set = await $.process.run(['/usr/bin/defaults', 'read', '-g', 'AppleLanguages'], { timeoutMs: 1_000 }).catch(() => undefined)
  return firstOf(set?.exitCode === 0 ? set.stdout : '')
}

/** `("tr-TR", "en-TR")`, one in each line. */
export const firstOf = (list: string): Language =>
  [...list.matchAll(/^[\s"(]*([a-z]{2,3})\b/gim)].map(([, code]) => code!.toLowerCase()).find(code => code === 'en' || code === 'tr') === 'tr' ? 'tr' : 'en'
