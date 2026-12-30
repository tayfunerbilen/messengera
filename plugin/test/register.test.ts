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
