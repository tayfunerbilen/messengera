import type { EngineInterface } from 'claude-code'
import { describe, expect, test } from 'claude-code/testing'

import { deviceIn, deviceMeant, forgetYes, grant, isGranted, latestDevice, noteAsked, wasAsked, writtenIn, type Device } from '../hooks/simulator'

const A = 'AAAAAAAA-0000-4000-8000-000000000001'
const B = 'AAAAAAAA-0000-4000-8000-000000000002'
const C = 'AAAAAAAA-0000-4000-8000-000000000003'
const row = (udid: string, name: string, state = 'Shutdown') => ({ udid, name, state })

describe('the simulator that a call means', () => {
  const twins = [row(A, 'Era Kasa', 'Booted'), row(B, 'Era Raf'), row(C, 'Era Raf')]
  const cases: [string, ReturnType<typeof row>[] | undefined, Record<string, unknown>, Device | undefined, unknown][] = [
    ['by name', twins, { device: 'Era Kasa' }, undefined, { id: A, name: 'Era Kasa' }],
    ['by number', twins, { udid: B.toLowerCase() }, undefined, { id: B, name: 'Era Raf' }],
    ['a name that two have', twins, { device: 'Era Raf' }, undefined, { problem: expect.stringContaining(C) }],
    ['one that is not there', twins, { device: 'Era' }, undefined, { problem: expect.stringContaining('no simulator “Era”') }],
    ['the last one', twins, {}, { id: B, name: 'Era Raf' }, { id: B, name: 'Era Raf' }],
    ['the only running one', twins, {}, undefined, { id: A, name: 'Era Kasa' }],
    ['none runs', [row(B, 'Era Raf')], {}, undefined, { problem: expect.stringContaining('none is running') }],
    ['no list, by number', undefined, { device: A }, undefined, { id: A, name: A }],
    ['no list: a name alone is not enough', undefined, { device: 'Era Kasa' }, { id: A, name: 'Era Kasa' }, { problem: expect.stringContaining('UDID'), isBlind: true }],
  ]
  for (const [name, list, input, latest, meant] of cases) {
    test(name, async () => {
      const run = async () => ({ exitCode: list ? 0 : 1, stdout: JSON.stringify({ devices: { iOS: list } }) })
      expect(await deviceMeant({ process: { run } } as unknown as EngineInterface, input, latest)).toEqual(meant as never)
    })
  }

  test('is the same one again in the call', () => {
    const device = { id: A, name: 'Era Kasa' }
    expect(deviceIn(writtenIn(device))).toEqual(device)
    expect(deviceIn({ device: 'Era Kasa' })).toBe(undefined)
  })
})

describe('a yes', () => {
  const kasa = { id: A, name: 'Era Kasa' }
  const raf = { id: B, name: 'Era Raf' }

  function engineOf() {
    const now = { session: 's1', isOn: true, meanwhile: undefined as (() => Promise<void>) | undefined }
    const kept: Record<string, { value?: unknown; version: number }> = {}
    const state = {
      get: async ({ key }: { key: string }) => (key === 'isOn' ? { value: now.isOn } : (kept[key] ?? { version: 0 })),
      set: async ({ key }: { key: string }, value: unknown, { ifVersion }: { ifVersion?: number } = {}) => {
        const { meanwhile } = now
        now.meanwhile = undefined
        await meanwhile?.()
        const version = kept[key]?.version ?? 0
        if (ifVersion !== undefined && ifVersion !== version) return { isSet: false }
        kept[key] = { value, version: version + 1 }
        return { isSet: true }
      },
    }
    return { now, engine: { state, session: { id: async () => now.session } } as unknown as EngineInterface }
  }

  test('counts for one simulator and one session', async () => {
    const { now, engine } = engineOf()
    await grant(engine, kasa, 's1')
    expect([await isGranted(engine, kasa), await isGranted(engine, raf)]).toEqual([true, false])
    await grant(engine, raf, 's1')
    expect(await latestDevice(engine)).toEqual(raf)
    // Another call that asked in the same moment takes nothing back.
    await noteAsked(engine, raf)
    expect(await isGranted(engine, raf)).toBe(true)
    now.session = 's2'
    expect(await isGranted(engine, kasa)).toBe(false)
  })

  test('ends with /callme off, and that the user was asked does not', async () => {
    const { engine } = engineOf()
    await noteAsked(engine, kasa)
    await grant(engine, kasa, 's1')
    await forgetYes(engine)
    expect([await isGranted(engine, kasa), await wasAsked(engine, kasa), await wasAsked(engine, raf)]).toEqual([false, true, false])
  })

  test('that comes too late counts for nothing', async () => {
    const { now, engine } = engineOf()
    now.session = 's2'
    expect(await grant(engine, kasa, 's1')).toBe(false)
    now.session = 's1'
    // Calls are switched off while it is written down.
    now.meanwhile = async () => ((now.isOn = false), forgetYes(engine))
    expect(await grant(engine, kasa, 's1')).toBe(false)
    now.isOn = true
    expect(await isGranted(engine, kasa)).toBe(false)
  })
})
