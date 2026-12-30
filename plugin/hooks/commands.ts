/** `/name and what follows`, as it would be typed at the Mac. */
export function commandIn(text: string): { name: string; args: string } | undefined {
  const found = /^\/([a-z][\w:-]*)(?:\s+([\s\S]*))?$/i.exec(text.trim())
  return found ? { name: found[1]!, args: found[2]?.trim() ?? '' } : undefined
}

/** They end the conversation or go on with another one, so the chat on the phone would lose its session. */
const NOT_FROM_PHONE = new Set(['clear', 'new', 'reset', 'exit', 'quit', 'resume', 'continue', 'branch', 'fork', 'rewind', 'login', 'logout'])

export const isRefused = (name: string) => NOT_FROM_PHONE.has(name.toLowerCase())
export const commandRefused = (name: string) => `/${name} buradan çalışmıyor, çünkü sohbeti kapatır ya da değiştirir. Mac'te yazabilirsin.`
export const commandFailed = (name: string, error: unknown) => `/${name} çalışmadı: ${String(error instanceof Error ? error.message : error).slice(0, 160)}`
/** Claude Code says so where no terminal belongs to the session. */
export const isOnlyAtMac = (text: string | undefined) => /isn't available over a remote connection/i.test(text ?? '')
export const commandOnlyAtMac = (name: string) => `Claude Code /${name} komutunu bu sohbette telefondan çalıştırmıyor. Mac'te yazabilirsin.`
export const RELOAD = 'reload-plugins'
/** Claude Code loads only plugins with changes anew, so this one may just go on. */
export const RELOAD_SENT = "Yenileme isteği Claude'a iletildi. Değişen eklentiler yeniden yüklenir."

export const commandRan = (name: string) => (name === RELOAD ? 'Eklentiler yenilendi.' : `/${name} çalıştı.`)

/** Without the colours of a terminal. A short line stands between the messages, more than that in a bubble. */
export function outputOf(text: string | undefined): { text: string; isNote?: true } | undefined {
  // eslint-disable-next-line no-control-regex
  const plain = text?.replace(/\u001b\[[0-9;?]*[A-Za-z]/g, '').trim()
  if (!plain) return undefined
  return plain.length <= 160 && !plain.includes('\n') ? { text: plain, isNote: true } : { text: plain }
}
