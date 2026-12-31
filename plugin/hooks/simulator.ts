import type { EngineInterface } from 'claude-code'

import { era, isUnknownCommand, service, type Commands } from './era'

type Input = Record<string, unknown>

/** The desktop app's own tool. For every simulator it opens a card that only a click at the Mac answers. */
export const APP_SIMULATOR = 'mcp__Claude_Code_iOS_Simulator__control'
/** Ours does the same work, and the user is asked on the phone. */
export const OUR_SIMULATOR = 'mcp__callme__simulator'

/** What the service can do with a simulator. */
export const ACTIONS = [
  'list', 'boot', 'launch', 'screenshot', 'inspect', 'tap', 'swipe', 'touch_path', 'text', 'press_key', 'button', 'rotate', 'set_appearance', 'appearance', 'open_url',
] as const
const ARGUMENTS = ['x', 'y', 'x2', 'y2', 'points', 'marker', 'text', 'key', 'count', 'name', 'duration', 'app_path', 'bundle_id', 'url', 'state', 'direction', 'read_screen']

/** `id`: the UDID in capitals. A name alone is never enough: it can change, and two can have the same. */
export type Device = { id: string; name: string }

const SIMULATORS = { plugin: 'callme', key: 'simulators' } as const
const ASKED = { plugin: 'callme', key: 'askedSimulators' } as const
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i

const text = (value: unknown) => (typeof value === 'string' ? value.trim() : '')

// ---- Which simulator a call means

/** For Claude: what stands in the way of knowing it. `isBlind`: this Mac could not list its simulators. */
export type Unclear = { problem: string; isBlind?: true }

async function listed($: EngineInterface): Promise<(Device & { isBooted: boolean })[] | undefined> {
  const ran = await $.process.run(['xcrun', 'simctl', 'list', 'devices', 'available', '-j'], { timeoutMs: 10_000 }).catch(() => undefined)
  if (ran?.exitCode !== 0) return undefined
  try {
    const { devices } = JSON.parse(ran.stdout) as { devices: Record<string, { udid: string; name: string; state: string }[]> }
    return Object.values(devices).flat().map(({ udid, name, state }) => ({ id: udid.toUpperCase(), name, isBooted: state === 'Booted' }))
  } catch {
    return undefined
  }
}

/**
 * The simulator that a call means. It is settled here and not by the service: what the user is asked about,
 * what they said yes to and what is moved has to be the same one.
 */
export async function deviceMeant($: EngineInterface, input: Input, latest?: Device): Promise<Device | Unclear> {
  const given = text(input.udid) || text(input.device)
  const all = await listed($)
  if (!all) return UUID.test(given) ? { id: given.toUpperCase(), name: given } : { problem: 'This Mac could not list its simulators just now. Try again, with the UDID in device.', isBlind: true }
  const names = (some: Device[]) => some.map(({ id, name }) => `“${name}” (${id})`).join(', ')
  const only = ({ id, name }: Device): Device => ({ id, name })
  if (given) {
    const found = all.filter(({ id, name }) => id === given.toUpperCase() || name === given)
    if (found.length === 1) return only(found[0]!)
    return { problem: found.length > 1 ? `Several simulators are called “${given}”: ${names(found)}. Give the UDID.` : `This Mac has no simulator “${given}”. It has: ${names(all)}.` }
  }
  const last = all.find(({ id }) => id === latest?.id)
  if (last) return only(last)
  const booted = all.filter(({ isBooted }) => isBooted)
  if (booted.length === 1) return only(booted[0]!)
  return { problem: `Name the simulator in device: ${booted.length > 1 ? `several are running: ${names(booted)}` : `none is running. This Mac has: ${names(all)}`}.` }
}

/** The one that `deviceMeant` has written into a call of ours. */
export const deviceIn = (input: Input): Device | undefined => {
  const udid = text(input.udid)
  return UUID.test(udid) ? { id: udid.toUpperCase(), name: text(input.device) || udid } : undefined
}

export const writtenIn = ({ id, name }: Device) => ({ device: name, udid: id })

// ---- What the user has said about it. The state survives a reload of the plugin.

export async function granted($: EngineInterface): Promise<Device[]> {
  const { value } = await $.state.get(SIMULATORS)
  return value && value.sessionId === (await $.session.id()) ? value.granted : []
}

export async function isGranted($: EngineInterface, device: Device) {
  return (await granted($)).some(({ id }) => id === device.id)
}

export async function latestDevice($: EngineInterface): Promise<Device | undefined> {
  return (await granted($)).at(-1)
}

/** The user said yes in this session, or uses it: the last one goes to the end. False: the session is another one by now, or has calls switched off. */
export async function grant($: EngineInterface, device: Device, sessionId: string) {
  for (let tries = 0; tries < 5; tries++) {
    const { version } = await $.state.get(SIMULATORS)
    // Read after the version: whoever ends the session or switches calls off changes the state after that.
    if ((await $.state.get({ plugin: 'callme', key: 'isOn' })).value !== true || (await $.session.id()) !== sessionId) return false
    const now = await granted($)
    const { isSet } = await $.state.set(SIMULATORS, { sessionId, granted: [...now.filter(({ id }) => id !== device.id), device] }, { ifVersion: version })
    if (isSet) return true
  }
  throw new Error('the yes could not be kept')
}

/** Every yes ends. That the user was asked stays. */
export async function forgetYes($: EngineInterface) {
  await $.state.set(SIMULATORS, null)
}

export async function wasAsked($: EngineInterface, device: Device) {
  return ((await $.state.get(ASKED)).value ?? []).includes(device.id)
}

/** From now on only a yes counts for it, no mode and no rule. Kept with the conversation, because a no outlasts /callme off and a restart. */
export async function noteAsked($: EngineInterface, device: Device) {
  for (let tries = 0; tries < 5; tries++) {
    const { value, version } = await $.state.get(ASKED)
    if (value?.includes(device.id)) return
    if ((await $.state.set(ASKED, [...(value ?? []), device.id], { ifVersion: version, lasts: 'transcript' })).isSet) return
  }
  throw new Error('the question could not be noted')
}

// ---- The service

/** False with an older service, undefined while it cannot be reached. */
export async function canSteer($: EngineInterface): Promise<boolean | undefined> {
  if (service.canSteer === undefined) {
    const { value, reason } = await era($, 'simulator', { sessionId: await $.session.id(), cwd: await $.session.cwd(), action: 'list' })
    if (value || reason) service.canSteer = !isUnknownCommand(reason)
  }
  return service.canSteer
}

export async function steer($: EngineInterface, input: Input, device: Device | undefined, signal?: AbortSignal) {
  const given = Object.fromEntries(ARGUMENTS.filter(key => input[key] !== undefined).map(key => [key, input[key]]))
  const sent: Commands['simulator'][0] = { ...given, sessionId: await $.session.id(), cwd: await $.session.cwd(), action: text(input.action), ...(device && { device: device.id }) }
  return era($, 'simulator', sent, signal)
}
