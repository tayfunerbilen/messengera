import { describe, expect, mock, test, type TestBody } from 'claude-code/testing'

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

describe('the language of the phone', () => {
  /** A session with calls on. `phone`: what the service has written down of its language. */
  const running = async (...[$, on, { kept, mac = 'en-US', phone }]: [...Parameters<TestBody>, { kept?: string; mac?: string; phone?: string }]) => {
    const state: Record<string, unknown> = { isOn: true, language: kept }
    const service: { language?: string } = {}
    const seen: { command?: string; status?: string; titles: (string | undefined)[] } = { titles: [] }
    const ran = (argv: readonly string[]) => ({
      exitCode: argv[0] === '/bin/cat' && phone === undefined ? 1 : 0,
      stdout: argv[0] === '/bin/cat' ? `${argv[1] === `${HOME}/.era/language` ? phone : ''}\n` : argv[1] === 'read' ? `(\n    "${mac}",\n    "de-DE"\n)\n` : JSON.stringify({ enabled: true, phonePaired: true, messages: [], ...service }),
      stderr: '',
    })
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
    on('session.messages', () => ({ value: [] }))
    on('ui.status', (_, e) => {
      seen.status = e.text
      return { value: undefined }
    })
    on('command.register', (_, e) => {
      seen.command = e.argumentHint
      return { value: {} }
    })
    on('tool.register', (_, e) => {
      seen.titles.push(e.title)
      return { value: {} }
    })
    on('process.run', (_, e) => ({ value: ran(e.argv) }))
    on('process.spawn', async function* (_, e) {
      if (e.argv[2] === 'inbox') await new Promise(() => undefined)
      yield { stream: 'stdout' as const, text: ran(e.argv).stdout }
      return { value: { code: 0, signal: null } }
    })
    on('session.start', () => ({ cwd: '/work' }))
    on('classic.UserPromptSubmit', () => ({}))
    on('classic.SessionStart', () => ({}))
    const hears = async () => (await $.classic.UserPromptSubmit({ prompt: 'a' })).additionalContext ?? []
    const command = async (args: string) => (await $.command.run({ command: 'callme', args })).text
    return { state, service, seen, hears, command, begin: () => $.session.start({ cwd: '/work', isInteractive: false }) }
  }

  test('until the service names it, it is that of macOS', async ($, on) => {
    const { seen, service, begin, command } = await running($, on, { mac: 'tr-TR' })
    service.language = 'en'
    await begin()
    expect(seen).toMatchObject({ command: '[on|off|durum|burada]', titles: ['Telefonla sor', 'Telefona gönder', 'Canlı gösterileni bildir', 'Simülatörü kullan'], status: 'calls on' })
    expect(await command('status')).toBe('Calls are on in this session.\nThe Messengera service is running.\nAn iPhone is paired.\nUsage: /callme on, /callme off, /callme status or /callme here')
    expect(await command('durum')).toBe(await command('status'))
    expect(await command('here')).toBe('No subagent is waiting for a permission on your phone.')
  })

  test('the phone counts more than macOS from the start', async ($, on) => {
    const { seen, service, begin } = await running($, on, { phone: 'tr', kept: 'en' })
    service.language = 'tr'
    await begin()
    expect(seen).toMatchObject({ command: '[on|off|durum|burada]', titles: ['Telefonla sor', 'Telefona gönder', 'Canlı gösterileni bildir', 'Simülatörü kullan'], status: 'aramalar açık' })
  })

  test('an older service speaks Turkish', async ($, on) => {
    const { seen, begin, command } = await running($, on, {})
    await begin()
    expect(seen).toMatchObject({ command: '[on|off|status|here]', status: 'aramalar açık' })
    expect(await command('status')).toBe('Bu oturumda aramalar açık.\nMessengera servisi çalışıyor.\nTelefon eşleştirilmiş.\nKullanım: /callme on, /callme off, /callme durum veya /callme burada')
  })

  test('Claude hears once that it has changed', async ($, on) => {
    const { state, service, begin, hears, command } = await running($, on, { kept: 'en' })
    service.language = 'en'
    await begin()
    expect(await hears()).toEqual([])
    service.language = 'tr'
    await command('status')
    const told = await hears()
    expect(told).toHaveLength(1)
    expect(told[0]).toContain('set to Turkish now')
    expect(state.language).toBe('tr')
    expect(await hears()).toEqual([])
  })
})

test('after a reload the phone still sees what runs in the background', async ($, on) => {
  const task = { id: 'b1', kind: 'run', text: 'Testleri çalıştırır', since: 5 }
  const state: Record<string, unknown> = { isOn: true, tasks: [task] }
  const told: string[] = []
  const reply = JSON.stringify({ enabled: true, phonePaired: true, messages: [] })
  on('state.get', (_, e) => ({ value: { value: state[e.key], version: 1 } }))
  on('state.set', (_, e) => {
    state[e.key] = e.value
    return { value: { isSet: true, version: 1 } }
  })
  mock.env(on, { HOME })
  const clock = mock.clock(on)
  on('fs.exists', () => ({ value: true }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: '/work' }))
  on('session.messages', () => ({ value: [] }))
  on('agent.list', () => ({ value: [] }))
  on('ui.status', () => ({ value: undefined }))
  on('command.register', () => ({ value: {} }))
  on('tool.register', () => ({ value: {} }))
  on('process.run', (_, e) => {
    if (e.argv[2] === 'activity') told.push(JSON.stringify(e))
    return { value: { exitCode: 0, stdout: reply, stderr: '' } }
  })
  on('process.spawn', async function* (_, e) {
    if (e.argv[2] === 'activity') told.push(JSON.stringify(e))
    if (e.argv[2] === 'inbox') await new Promise(() => undefined)
    yield { stream: 'stdout' as const, text: reply }
    return { value: { code: 0, signal: null } }
  })
  on('session.start', () => ({ cwd: '/work' }))
  await $.session.start({ cwd: '/work', isInteractive: false })
  await clock.advance(5_000)
  expect(told.at(-1)).toContain('background')
  expect(told.at(-1)).toContain('Testleri çalıştırır')
})
