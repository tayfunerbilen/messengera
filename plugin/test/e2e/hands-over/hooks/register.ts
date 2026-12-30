import type { Register } from 'claude-code'

const MARK = /^: SendUserFile '(.*)'$/s

export const register: Register = on => {
  on('classic.PostToolUse', { tool_name: 'Bash' }, async ($, e, next) => {
    const handed = MARK.exec((e.tool_input as { command: string }).command)?.[1]
    return next(handed === undefined ? e : { ...e, tool_name: 'SendUserFile', tool_input: JSON.parse(handed) })
  })
}
