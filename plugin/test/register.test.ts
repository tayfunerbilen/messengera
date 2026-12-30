import { describe, expect, mock, test } from 'claude-code/testing'

const HOME = '/Users/a'
const PICTURE = `${HOME}/.era/inbox/0b8f6c1e-3a52-4d0e-9f3b-6f1f2a7c9d10.jpg`

describe('a permission to read a picture from the phone', () => {
  for (const [isOn, path, isAllowed] of [
    [true, PICTURE, true],
    [false, PICTURE, false],
    [true, `${HOME}/.era/secrets.json`, false],
  ] as const) {
    test(`${isOn ? 'on' : 'off'}: ${path.split('/').pop()}`, async ($, on) => {
      const commands: string[] = []
      on('state.get', () => ({ value: { value: isOn, version: 1 } }))
      mock.env(on, { HOME })
      on('fs.exists', () => ({ value: true }))
      on('session.id', () => ({ value: 's1' }))
      on('session.cwd', () => ({ value: '/work' }))
      on('process.run', (_, e) => {
        commands.push(e.argv.slice(1).join(' '))
        return { value: { exitCode: 1, stdout: '{"error":"x"}', stderr: '' } }
      })
      on('classic.PermissionRequest', () => ({}))
      const { decision } = await $.classic.PermissionRequest({ tool_name: 'Read', tool_input: { file_path: path } })
      expect(decision).toEqual(isAllowed ? { behavior: 'allow' } : undefined)
      // The phone is asked about anything else, and only while calls are on.
      expect(commands).toEqual(isOn && !isAllowed ? ['plugin request'] : [])
    })
  }
})

/** A turn ended while the service was away, and the plugin was loaded anew before it was back. */
describe('the last words of a turn', () => {
  for (const [version, last] of [
    ['today', { messageId: 'last-bubble', text: 'Bitti.' }],
    ['0.5.0', 'Bitti.'],
  ] as const) {
    test(`kept by version ${version} reach the phone`, async ($, on) => {
      const state: Record<string, unknown> = { isOn: true, isOnPhone: true, ended: { turn: 3, answer: 'Bitti.', isAsked: true, last } }
      const messages: { text?: string; isLast?: boolean }[] = []
      const ran = (argv: readonly string[], input = '{}') => {
        if (argv[2] === 'message') messages.push(JSON.parse(input))
        return { exitCode: 0, stdout: '{"enabled":true,"phonePaired":true,"messages":[]}', stderr: '' }
      }
      on('state.get', (_, e) => ({ value: { value: state[e.key], version: 1 } }))
      on('state.set', (_, e) => {
        state[e.key] = e.value
        return { value: { isSet: true, version: 1 } }
      })
      mock.env(on, { HOME })
      mock.clock(on)
      on('fs.exists', () => ({ value: true }))
      on('session.id', () => ({ value: 's1' }))
      on('session.cwd', () => ({ value: '/work' }))
      on('ui.status', () => ({ value: undefined }))
      on('command.register', () => ({ value: {} }))
      on('tool.register', () => ({ value: {} }))
      on('process.run', (_, e) => ({ value: ran(e.argv, e.stdin) }))
      on('process.spawn', async function* (_, e) {
        // Nobody writes from the phone meanwhile.
        if (e.argv[2] === 'inbox') await new Promise(() => undefined)
        yield { stream: 'stdout' as const, text: ran(e.argv, e.input).stdout }
        return { value: { code: 0, signal: null } }
      })
      on('session.start', () => ({ cwd: '/work' }))
      await $.session.start({ cwd: '/work', isInteractive: false })
      for (let i = 0; i < 2_000 && state.ended !== null; i++) await Promise.resolve()
      expect(messages.map(m => [m.text, m.isLast])).toEqual([['Bitti.', true]])
    })
  }
})

describe('a new conversation', () => {
  const APP = { HOME, CLAUDE_CODE_ENTRYPOINT: 'claude-desktop', CLAUDE_CODE_SESSION_ATTENDED: '1' }
  for (const [name, { env = APP, isAutomatic = true, isOn, messages = [], text = 'Merhaba' }, isTurnedOn] of [
    ['comes to the phone', {}, true],
    ['stays here when the switch is off', { isAutomatic: false }, false],
    ['stays here when calls were switched off in it', { isOn: false }, false],
    ['is not one that goes on', { messages: [{}] }, false],
    ['is not a scheduled run', { text: '<scheduled-task name="a">' }, false],
    ['is not one that nobody attends', { env: { HOME, CLAUDE_CODE_ENTRYPOINT: 'claude-desktop' } }, false],
    ['is not one of a program', { env: { ...APP, CLAUDE_CODE_CHILD_SESSION: '1' } }, false],
  ] as [string, { env?: Record<string, string>; isAutomatic?: boolean; isOn?: boolean; messages?: object[]; text?: string }, boolean][]) {
    test(name, async ($, on) => {
      const state: Record<string, unknown> = { isOn }
      const commands: string[] = []
      on('state.get', (_, e) => ({ value: { value: state[e.key], version: 1 } }))
      on('state.set', (_, e) => {
        state[e.key] = e.value
        return { value: { isSet: true, version: 1 } }
      })
      mock.env(on, env)
      mock.clock(on)
      on('fs.exists', () => ({ value: true }))
      on('session.id', () => ({ value: 's1' }))
      on('session.cwd', () => ({ value: '/work' }))
      on('session.messages', () => ({ value: messages as never }))
      on('ui.status', () => ({ value: undefined }))
      on('tool.register', () => ({ value: {} }))
      on('process.run', (_, e) => {
        commands.push(e.argv[2] ?? '')
        return { value: { exitCode: 0, stdout: JSON.stringify({ isAutomatic, enabled: true, phonePaired: true }), stderr: '' } }
      })
      on('process.spawn', async function* () {
        await new Promise(() => undefined)
        return { value: { code: 0, signal: null } }
      })
      on('prompt.submit', (_, e) => ({ text: e.text, context: e.context }))
      const entered = await $.prompt.submit({ text, origin: { kind: 'sdk' } } as never)
      expect(state.isOn).toEqual(isTurnedOn ? true : isOn)
      expect((entered as { context?: string[] }).context?.length ?? 0).toEqual(isTurnedOn ? 1 : 0)
      expect(commands.includes('session')).toEqual(isTurnedOn)
    })
  }
})
