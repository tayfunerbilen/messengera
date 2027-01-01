import { describe, expect, test } from 'claude-code/testing'

import { Prompts, type Prompt } from '../hooks/prompts'
import type { Session } from '../hooks/session'
import type { CallmeMessage } from '../types'
import { Clock, settled } from './clock'
import './speaking'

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
  isBroken = false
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
      if (this.isBroken) return Promise.reject(new Error('not now'))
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
      if (!this.prompts.find(text) && this.prompts.isStray(text)) {
        finish({ drop: 'blocked' })
        continue
      }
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

  test('several that enter as one message are all read, and no other', async () => {
    const c = await claude()
    for (const id of ['a', 'evet', 'c']) await c.add(id, { isAlone: true })
    await c.add('e')
    c.conversation.push('e', 'a\nevet\nc')
    c.prompts.enter(c.prompts.find('c')!)
    await c.step()
    expect(c.acks.map(([id]) => id).sort()).toEqual(['a', 'c', 'evet'])
    expect(c.prompts.progress('e')).toBe('queued')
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

describe('an error', () => {
  const broken = async (c: FakeClaude, times: number) => {
    c.isBroken = true
    for (let i = 0; i < times; i++) {
      c.prompts.flush()
      await c.clock.pass(0)
    }
  }

  test('is final after five in a row', async () => {
    const c = await claude()
    c.isBroken = true
    await c.add('a')
    await c.clock.pass(120_000)
    expect(c.submits.length).toBe(5)
    expect(c.acks).toEqual([['a', false]])
  })

  test('is no reason to give up after many refusals', async () => {
    const c = await claude()
    await c.stop()
    await c.add('a')
    await c.clock.pass(0)
    for (let i = 0; i < 10; i++) {
      c.prompts.flush()
      await c.clock.pass(60_000)
    }
    expect(c.submits.length).toBe(11)
    c.isStopped = false
    await broken(c, 4)
    expect(c.acks).toEqual([])
    c.isBroken = false
    await c.clock.pass(60_000)
    await c.take()
    await c.step()
    expect(c.acks).toEqual([['a', true]])
  })
})

describe('taken back while Claude Code holds them', () => {
  test('they do not enter the next conversation, and are neither read nor refused', async () => {
    const c = await claude()
    await c.add('a')
    await c.add('answer', { isOwn: true })
    await c.prompts.clear()
    await c.take()
    await c.clock.pass(5_000)
    expect(c.conversation).toEqual([])
    expect(c.acks).toEqual([])
    expect(c.lost).toEqual([])
    // Back in their own conversation: the service offers the message again, the answer comes from here.
    await c.start()
    await c.clock.pass(10)
    const known = await c.prompts.known('a')
    expect([known.isOnItsWay, known.delivered]).toEqual([undefined, undefined])
    await c.add('a')
    await c.take()
    await c.step()
    expect(c.conversation).toEqual(['sonra answer', 'a'])
    expect(c.acks).toEqual([['a', true]])
  })

  test('nothing waits for a moment that comes after the end of the conversation', async () => {
    const c = await claude()
    await c.stop()
    await c.add('a')
    c.isStopped = false
    c.prompts.flush(400)
    await c.prompts.clear()
    await c.clock.pass(5_000)
    expect(c.submits.length).toBe(1)
  })

  test('the same words of somebody else pass', async () => {
    const c = await claude()
    await c.add('a')
    await c.prompts.clear()
    await c.take()
    expect(c.prompts.isStray('a')).toBe(false)
  })

  test('with the calls off a message has failed for good, but not what has entered or was decided', async () => {
    const c = await claude()
    await c.add('entered')
    await c.take()
    await c.add('held')
    await c.stop()
    await c.add('answer', { isOwn: true })
    c.isStopped = false
    await c.prompts.giveUp()
    c.prompts.flush()
    await c.clock.pass(5_000)
    await c.take()
    await c.step()
    expect(c.conversation).toEqual(['entered', 'sonra answer'])
    // The service tells the phone about the other one itself.
    expect(c.acks).toEqual([['entered', true]])
    expect(await c.prompts.known('held')).toEqual({ id: 'held', delivered: false })
    expect(c.refusing.at(-1)).toBe(false)
  })
})

test('an earlier moment is not put off by a later one', async () => {
  const c = await claude()
  await c.stop()
  await c.add('a')
  c.prompts.flush()
  c.prompts.flush(400)
  await c.clock.pass(10)
  expect(c.submits.length).toBe(2)
  c.prompts.flush(400)
  c.prompts.flush()
  await c.clock.pass(10)
  expect(c.submits.length).toBe(3)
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

  /** Version 0.5.0 kept a message with its text alone, and not what Claude Code holds. */
  const after050 = async (...conversation: string[]) => {
    const c = await claude()
    await c.add('a')
    c.kept = [{ id: 'a', text: 'a' }]
    c.ids = undefined
    c.conversation = conversation
    c.prompts = c.plugin()
    await c.start()
    await c.clock.pass(10)
    return c
  }

  test('does not submit again what version 0.5.0 left in the queue', async () => {
    const c = await after050()
    expect(await c.prompts.known('a')).toEqual({ isOnItsWay: true })
    // Another message, and one more copy of the plugin.
    await c.add('b')
    c.prompts = c.plugin()
    await c.start()
    expect(await c.prompts.known('a')).toEqual({ isOnItsWay: true })
    await c.take()
    await c.step()
    expect(c.conversation).toEqual(['a', 'b'])
    expect(c.acks).toEqual([['a', true], ['b', true]])
  })

  test('finds what entered before version 0.5.0 was gone', async () => {
    const c = await after050('a')
    await c.prompts.findOrphans()
    await c.clock.pass(10)
    expect(c.submits.length).toBe(1)
    expect(c.acks).toEqual([['a', true]])
  })

  test('submits what version 0.5.0 lost, but only if the service still offers it', async () => {
    const [offered, given] = [await after050(), await after050()]
    await offered.prompts.known('a')
    for (const c of [offered, given]) {
      await c.prompts.findOrphans()
      await c.clock.pass(10)
    }
    expect(offered.submits.map(s => s.text)).toEqual(['a', 'a'])
    expect(given.submits.length).toBe(1)
    expect((await given.prompts.known('a')).isOnItsWay).toBeUndefined()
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
