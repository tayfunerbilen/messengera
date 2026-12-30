import { describe, expect, test } from 'claude-code/testing'

import { Bubbles, StepText } from '../hooks/bubbles'

/** The bubbles of a text, written in pieces of `size` characters. */
function cut(text: string, size = 7) {
  const bubbles = new Bubbles()
  const out: string[] = []
  for (let i = 0; i < text.length; i += size) out.push(...bubbles.add(text.slice(i, i + size)))
  return [...out, bubbles.end()].filter(Boolean)
}
const long = 'Uzun bir paragraf, birkaç cümle sürüyor. '.repeat(6).trim()

describe('bubbles', () => {
  test('one for each long paragraph, the first one at once', () => {
    expect(cut(`Baktım.\n\n${long}\n\n${long} İki.\n\nBitti.`)).toEqual(['Baktım.', long, `${long} İki.`, 'Bitti.'])
  })
  test('short paragraphs share one after the first', () => {
    expect(cut('Baktım.\n\nİyi.\n\nHızlı.\n\nBitti.')).toEqual(['Baktım.', 'İyi.\n\nHızlı.\n\nBitti.'])
  })
  const whole = {
    'a list after its introduction': 'Şunlar var:\n\n- bir\n\n- iki\n\n- üç',
    'a numbered list with blank lines': '1. bir\n\n2. iki\n   devamı\n\n   daha',
    'a heading and its paragraph': `## Durum\n\n${long}`,
    'code with blank lines': '```ts\nconst a = 1\n\nconst b = 2\n\n\nconst c = 3\n```',
    'code with a fence inside': '````md\n```\na\n\nb\n```\n\nc\n````',
    'one line': 'Evet.',
  }
  for (const [name, text] of Object.entries(whole)) test(`not cut: ${name}`, () => expect(cut(text)).toEqual([text]))

  test('how the text arrives changes nothing', () => {
    const text = `Baktım.\n\n${long}\n\nŞunlar:\n\n- a\n- b\n\n${long}\n\n\`\`\`\nx\n\ny\n\`\`\`\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nSon.`
    const once = cut(text, text.length)
    for (const size of [1, 2, 3, 11, 50]) expect(cut(text, size)).toEqual(once)
    expect(once.join('\n\n')).toBe(text)
  })
  test('a long list does not wait for its end', () => {
    for (const between of ['\n', '\n\n']) {
      const items = Array.from({ length: 10 }, (_, i) => `${i + 1}. ${long.slice(0, 180)}\n   - ayrıntı`)
      const text = `Plan şöyle.\n\n${items.join(between)}`
      const bubbles = cut(text)
      expect(bubbles.length).toBeGreaterThan(2)
      for (const bubble of bubbles.slice(1)) {
        expect(bubble).toMatch(/^\d+\. /)
        expect(bubble.length).toBeLessThan(1_000)
      }
      expect(cut(text, 1)).toEqual(bubbles)
      expect(bubbles.join('').replace(/\s/g, '')).toBe(text.replace(/\s/g, ''))
    }
  })
  test('a long paragraph is cut after a sentence, never within code', () => {
    const text = `${'Sürüm 1.5 için `a. b` ayarı gerekiyor. '.repeat(60)}Bitti.`
    const bubbles = cut(text)
    expect(bubbles.length).toBeGreaterThan(2)
    for (const bubble of bubbles) expect(bubble).toMatch(/^(Sürüm|Bitti).*(gerekiyor|Bitti)\.$/s)
    expect(cut(text, 1)).toEqual(bubbles)
    expect(bubbles.join(' ')).toBe(text)
  })
  test('code within a sentence opens no block', () => {
    expect(cut(`Kısa.\n\n\`\`\`npm i\`\`\` yaz. ${long}\n\n${long}`)).toHaveLength(3)
  })
  test('nothing comes from nothing', () => expect(cut('\n\n  \n')).toEqual([]))
})

describe('the text of one request', () => {
  const engine = { kind: 'engine', ref: 1 } as const
  const say = (text: string, index = 0) => ({ kind: 'text', index, text, ref: 1 }) as const
  const first = 'Baktım.'
  const answer = `${first}\n\n${long}\n\nBitti.`
  type Chunk = Parameters<StepText['add']>[0]
  function run(chunks: Chunk[], whole: string, hasTools = false) {
    const bubbles = new Bubbles()
    const step = new StepText(bubbles)
    return [...chunks.flatMap(chunk => step.add(chunk)), ...step.end(whole, hasTools), bubbles.end()].filter(Boolean)
  }

  test('signs of life change nothing', () => {
    expect(run([engine, engine, say(first), engine, say('\n\n' + long), engine, say('\n\nBitti.'), engine], answer)).toEqual([first, long, 'Bitti.'])
  })
  test('an answer that begins anew is not doubled', () => {
    expect(run([engine, engine, say(`${first}\n\n${long.slice(0, 50)}`), engine, engine, say(answer)], answer)).toEqual([first, long, 'Bitti.'])
  })
  test('another answer after the break comes whole', () => {
    expect(run([say(`${first}\n\nyarım ka`), engine, engine, say('Şöyle.\n\nOldu.')], 'Şöyle.\n\nOldu.')).toEqual([first, 'Şöyle.', 'Oldu.'])
  })
  test('a new start is seen by its thoughts, too', () => {
    const think = { kind: 'thinking', index: 0, text: 'x', ref: 1 } as unknown as Chunk
    expect(run([think, say(`${first}\n\nyarım`, 1), think, say(answer, 1)], answer)).toEqual([first, long, 'Bitti.'])
  })
  test('an answer that came without a stream', () => expect(run([], answer)).toEqual([first, long, 'Bitti.']))
  test('words before a tool go out at once', () => {
    const tool = { kind: 'tool', index: 1, id: 't', name: 'Bash', ref: 1 } as Chunk
    const bubbles = new Bubbles()
    const step = new StepText(bubbles)
    step.add(say('Testleri çalıştırıyorum.'))
    expect(step.add(tool)).toEqual(['Testleri çalıştırıyorum.'])
    expect(step.end('Testleri çalıştırıyorum.', true)).toEqual([])
  })
  test('blocks are paragraphs', () => expect(run([say('Birinci.'), engine, engine, say('İkinci.', 2)], 'Birinci.İkinci.')).toEqual(['Birinci.', 'İkinci.']))
})
