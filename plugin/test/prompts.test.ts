import { describe, expect, test } from 'claude-code/testing'

import { Prompts, type Prompt } from '../hooks/prompts'
import type { Session } from '../hooks/session'
import type { CallmeMessage } from '../types'
import { Clock, settled } from './clock'

const WAITING = 'the prompt was removed from the queue before it ran'
const STOPPED = 'the session was stopped and nobody has sent input since'

/** Claude Code as far as prompts go: it holds them until a step takes them, or refuses them after a stop. */
class FakeClaude {
  clock = new Clock()
  submits: { text: string; isOwnTurn: boolean }[] = []
  queue: { text: string; finish: (r: { drop?: string }) => void }[] = []
  acks: [id: string, delivered: boolean][] = []
  refusing: boolean[] = []
  lost: string[] = []
  kept: CallmeMessage[] = []
  ids: string[] | undefined
  conversation: string[] = []
  isStopped = false
  isBusy = false
  isLimited = false
  wasStopped = false
  prompts = this.plugin()

  plugin() {
    return new Prompts({
      isBusy: () => this.isBusy,
      isLimited: () => this.isLimited,
      wasStopped: () => this.wasStopped,
      isRefusing: is => void this.refusing.push(is),
      lost: p => void this.lost.push(p.id),
    })
  }

  session = {
    after: this.clock.after,
    submit: ({ text, wait }: { text: string; wait?: boolean }) => {
      this.submits.push({ text, isOwnTurn: wait !== false })
      if (this.isStopped) return Promise.resolve({ drop: STOPPED })
      return new Promise(finish => this.queue.push({ text, finish: finish as never }))
    },
    said: async () => this.conversation,
    acknowledge: async (id: string, delivered: boolean) => void this.acks.push([id, delivered]),
    received: async () => this.kept,
    keepReceived: async (list: CallmeMessage[]) => void (this.kept = list),
    queued: async () => this.ids,
    keepQueued: async (ids: string[] | null) => void (this.ids = ids ?? undefined),
  } as unknown as Session

  start = () => this.prompts.restore(this.session)

  async add(id: string, more: Partial<Prompt> = {}) {
    await this.prompts.add({ id, now: id, later: `sonra ${id}`, at: Date.now(), ...more })
    await this.clock.pass(0)
  }

  /** The running turn, or a new one, takes everything that waits. */
  async take(count = this.queue.length) {
    for (const { text, finish } of this.queue.splice(0, count)) {
      this.conversation.push(text)
      const own = this.prompts.find(text)
      if (own) this.prompts.enter(own)
      finish({})
    }
    await settled()
  }

  async step() {
    this.prompts.read()
    await settled()
  }

  async stop() {
    this.isStopped = true
    for (const { finish } of this.queue.splice(0)) finish({ drop: WAITING })
    await settled()
  }
}

async function claude() {
  const c = new FakeClaude()
  await c.start()
  return c
}

describe('words from the phone', () => {
  test('are read when the next request begins, not when they are taken', async () => {
    const c = await claude()
    await c.add('a')
    await c.step()
    expect(c.acks).toEqual([])
    await c.take()
    expect(c.acks).toEqual([])
    await c.step()
    await c.step()
    expect(c.acks).toEqual([['a', true]])
    expect(c.submits).toEqual([{ text: 'a', isOwnTurn: false }])
    expect(await c.prompts.known('a')).toEqual({ id: 'a', delivered: true })
  })

  test('two keep their order and are settled each', async () => {
    const c = await claude()
    c.isBusy = true
    await c.add('a')
    await c.add('b')
    await c.take()
    await c.step()
    expect(c.submits.map(s => s.text)).toEqual(['sonra a', 'sonra b'])
    expect(c.acks).toEqual([['a', true], ['b', true]])
  })

  test('the same words twice are two messages', async () => {
    const c = await claude()
    await c.add('1', { now: 'evet' })
    await c.add('2', { now: 'evet' })
    await c.take(1)
    await c.step()
    expect(c.acks).toEqual([['1', true]])
    await c.take()
    await c.step()
    expect(c.acks).toEqual([['1', true], ['2', true]])
  })

  test('are not submitted again when the service offers them again', async () => {
    const c = await claude()
    await c.add('a')
    expect(await c.prompts.known('a')).toEqual({ isOnItsWay: true })
    await c.take()
    expect(await c.prompts.known('a')).toEqual({ isOnItsWay: true })
  })

  test('nothing overtakes an instruction that starts a turn of its own', async () => {
    const c = await claude()
    await c.add('a', { isAlone: true })
    await c.add('b')
    expect(c.submits.map(s => s.isOwnTurn)).toEqual([true, true])
    await c.take()
    await c.add('c')
    expect(c.submits.at(-1)!.isOwnTurn).toBe(false)
  })

  test('that waited for hours say so', async () => {
    const c = await claude()
    await c.add('a', { at: Date.now() - 3 * 3_600_000 - 1_000 })
    expect(c.submits[0]!.text).toBe('[Bu mesajı 3 saat önce yazdım] a')
  })
})

describe('after a stop at the Mac', () => {
  test('they wait, unread, and go in order once Claude takes something again', async () => {
    const c = await claude()
    await c.add('a')
    await c.stop()
    await c.add('b')
    expect(c.acks).toEqual([])
    expect(c.refusing.at(-1)).toBe(true)
    c.prompts.flush()
    await c.clock.pass(10)
    expect(c.acks).toEqual([])
    expect(c.refusing.at(-1)).toBe(true)

    c.isStopped = false
    c.prompts.flush()
    await c.clock.pass(10)
    await c.take()
    await c.step()
    expect(c.conversation).toEqual(['sonra a', 'sonra b'])
    expect(c.acks).toEqual([['a', true], ['b', true]])
    expect(c.refusing.at(-1)).toBe(false)
  })

  test('an unknown refusal is final only without a stop', async () => {
    for (const wasStopped of [true, false]) {
      const c = await claude()
      await c.add('a')
      c.queue.pop()!.finish({ drop: 'another plugin does not like it' })
      c.wasStopped = wasStopped
      await c.clock.pass(1_500)
      expect(c.acks).toEqual(wasStopped ? [] : [['a', false]])
      expect(c.lost).toEqual(wasStopped ? [] : ['a'])
    }
  })
})

test('during a usage limit nothing is submitted', async () => {
  const c = await claude()
  c.isLimited = true
  await c.add('a')
  await c.add('b')
  expect(c.submits).toEqual([])
  c.isLimited = false
  c.prompts.flush()
  await c.clock.pass(10)
  expect(c.submits.map(s => s.text)).toEqual(['sonra a', 'sonra b'])
})

describe('a new copy of the plugin', () => {
  test('knows what Claude Code still holds and does not submit it again', async () => {
    const c = await claude()
    await c.add('a')
    c.prompts = c.plugin()
    await c.start()
    await c.clock.pass(10)
    expect(c.submits.length).toBe(1)
    await c.take()
    await c.step()
    expect(c.acks).toEqual([['a', true]])
  })

  test('finds what entered while there was none', async () => {
    const c = await claude()
    await c.add('a')
    await c.add('b')
    c.conversation.push('a')
    c.prompts = c.plugin()
    await c.start()
    await c.prompts.findOrphans()
    await c.clock.pass(10)
    expect(c.acks).toEqual([['a', true]])
    expect(c.submits.map(s => s.text)).toEqual(['a', 'b', 'sonra b'])
  })

  test('does not submit again what has entered, in no process', async () => {
    for (const isSameProcess of [true, false]) {
      const c = await claude()
      await c.add('a')
      await c.take()
      if (!isSameProcess) c.ids = undefined
      c.prompts = c.plugin()
      await c.start()
      await c.clock.pass(10)
      expect(await c.prompts.known('a')).toEqual({ isOnItsWay: true })
      await c.step()
      expect(c.submits.length).toBe(1)
      expect(c.acks).toEqual([['a', true]])
    }
  })

  test('after a stop puts them back', async () => {
    const c = await claude()
    await c.add('a')
    c.prompts = c.plugin()
    await c.start()
    c.prompts.dropOrphans()
    c.prompts.flush()
    await c.clock.pass(10)
    expect(c.submits.map(s => s.text)).toEqual(['a', 'sonra a'])
  })

  test('in a new process leaves chat messages to the service, but brings its own', async () => {
    const c = await claude()
    await c.add('a')
    await c.add('answer', { isOwn: true })
    c.queue = []
    c.ids = undefined
    c.prompts = c.plugin()
    await c.start()
    await c.clock.pass(10)
    expect(c.submits.map(s => s.text)).toEqual(['a', 'answer', 'sonra answer'])
    expect((await c.prompts.known('a')).isOnItsWay).toBeUndefined()
    expect((await c.prompts.known('a')).delivered).toBeUndefined()
    await c.take()
    await c.step()
    expect(c.acks).toEqual([])
  })
})
