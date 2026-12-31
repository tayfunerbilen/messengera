import { describe, expect, mock, test } from 'claude-code/testing'

import { absolutePaths, refusedNote } from '../hooks/requests'
import { filesResult, fromPhone, noFilesSent, rule, ruleForAgents, RULE_OFF, SEND_FILES } from '../hooks/words'
import { inEnglish } from './speaking'

describe('the paths of files', () => {
  test('are absolute, and one file goes once', () => {
    expect(absolutePaths(['a.mp3', './a.mp3', '/work/a.mp3', '/work//./a.mp3', 'x/b.pdf'], '/work')).toEqual(['/work/a.mp3', '/work/x/b.pdf'])
  })
  test('keep what only the file system knows', () => {
    expect(absolutePaths(['~/a.mp3', '../a.mp3', 'x/.gizli/a.mp3'], '/work')).toEqual(['~/a.mp3', '/work/../a.mp3', '/work/x/.gizli/a.mp3'])
  })
})

describe('refused files', () => {
  test('nothing to tell', () => expect(refusedNote([])).toBeUndefined())
  test('one line, with every name once', () => {
    expect(refusedNote([{ file: 'film.mov', reason: 'Video en fazla 40 dakika olabilir.' }])).toBe('Bir dosya gönderilemedi. film.mov: Video en fazla 40 dakika olabilir.')
    expect(
      refusedNote([
        { file: 'a.pdf', reason: 'Dosya bulunamadı: a.pdf' },
        { file: 'b.key', reason: 'Gizli bilgi içerebilir.' },
      ]),
    ).toBe('2 dosya gönderilemedi. Dosya bulunamadı: a.pdf. b.key: Gizli bilgi içerebilir.')
  })
  test('in English', inEnglish(() => {
    expect(refusedNote([{ file: 'film.mov', reason: 'Videos can be 40 minutes at most.' }])).toBe('A file couldn\'t be sent. film.mov: Videos can be 40 minutes at most.')
    expect(refusedNote([{ file: 'a.pdf', reason: 'Not found: a.pdf' }, { file: 'b.key', reason: 'Empty.' }])).toBe('2 files couldn\'t be sent. Not found: a.pdf. b.key: Empty.')
  }))
  test('Claude hears what went and what did not', () => {
    const result = filesResult(['/w/a.mp3', '/w/b.key', '/w/x/a.mp3'], [
      { file: 'b.key', reason: 'Gizli.' },
      { file: 'a.mp3', reason: 'Boş.' },
    ])
    expect(result.split('\n')).toEqual([
      'On their way to the chat on the user\'s phone: a.mp3. The phone does not ring for them.',
      'NOT sent, and the user does not know about it:',
      '- b.key: Gizli.',
      '- a.mp3: Boş.',
    ])
    expect(filesResult(['/w/a.mp3'], [])).not.toContain('NOT')
  })
})

test('Claude knows how files reach the phone, and when no longer', () => {
  for (const text of [rule(), ruleForAgents()]) {
    expect(text).toContain('SendUserFile')
    expect(text).toContain('mcp__callme__send_files')
  }
  expect(RULE_OFF).toContain('mcp__callme__send_files')
  expect(fromPhone('Merhaba')).toContain('hand the file over')
  expect(SEND_FILES.description).toContain('SendUserFile')
})

test('a call with files waits for the service as long as it takes', async ($, on) => {
  const ran: string[] = []
  mock.env(on, { HOME: '/Users/a' })
  on('fs.exists', () => ({ value: true }))
  on('ui.log', () => ({ value: undefined }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: '/work' }))
  on('process.run', (_, e) => {
    ran.push(`run ${e.argv[2]}`)
    return { value: { exitCode: 1, stdout: '{"error":"x"}', stderr: '' } }
  })
  on('process.spawn', async function* (_, e) {
    ran.push(`spawn ${e.argv[2]}`)
    yield { stream: 'stdout', text: '{"error":"x"}' } as const
    return { value: { code: 1 } }
  })
  await $.tool.call({ tool: 'mcp__callme__call_user', title: 't', summary: 'Hazır.', question: 'Beğendin mi?', images: ['a.mov'] })
  await $.tool.call({ tool: 'mcp__callme__call_user', title: 't', summary: 'Hazır.', question: 'Beğendin mi?' })
  expect(ran).toEqual(['spawn request', 'run request'])
})

describe('send_files', () => {
  /** `answer`: what `era plugin files` prints; an exit code when it fails. */
  const cases: [string, Record<string, unknown>, { code: number; out: object }, { result?: string; deny?: string }, unknown][] = [
    ['sends', { files: ['a.mp3', '/x/b.pdf'], text: 'Bak' }, { code: 0, out: { messageIds: ['1'], refused: [] } }, { result: filesResult(['a.mp3', 'b.pdf'], []) },
      { sessionId: 's1', cwd: '/work', files: ['/work/a.mp3', '/x/b.pdf'], text: 'Bak', isHere: false }],
    ['tells why nothing went', { files: ['a.key'] }, { code: 1, out: { error: 'Gizli.' } }, { deny: noFilesSent('Gizli.') }, { sessionId: 's1', cwd: '/work', files: ['/work/a.key'], isHere: false }],
    ['needs files', { files: [] }, { code: 0, out: {} }, { deny: 'files is needed: the paths of the files. Nothing was sent.' }, undefined],
  ]
  for (const [name, input, { code, out }, expected, sent] of cases) {
    test(name, async ($, on) => {
      let given: unknown
      mock.env(on, { HOME: '/Users/a' })
      on('fs.exists', () => ({ value: true }))
      on('ui.log', () => ({ value: undefined }))
      on('session.id', () => ({ value: 's1' }))
      on('session.cwd', () => ({ value: '/work' }))
      on('process.spawn', async function* (_, e) {
        // The hook may wait for messages on their way first.
        if (e.argv[1] === 'plugin') {
          expect(e.argv.slice(1)).toEqual(['plugin', 'files'])
          given = JSON.parse(e.input ?? '')
          yield { stream: 'stdout', text: JSON.stringify(out) } as const
          return { value: { code } }
        }
        return { value: { code: 0 } }
      })
      const answer = await $.tool.call({ tool: 'mcp__callme__send_files', ...input })
      if (expected.deny) expect(answer.deny ?? answer.text).toContain(expected.deny)
      else expect(answer.result).toBe(expected.result)
      expect(given).toEqual(sent)
    })
  }
})
