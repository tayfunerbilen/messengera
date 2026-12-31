import { describe, expect, test } from 'claude-code/testing'

import { carryOut, changeIn, ultracodeIn } from '../hooks/tuning'
import { inEnglish } from './speaking'

/** The answers of Claude Code 2.1.358. */
const ANSWERS: Record<string, string> = {
  'model best': 'Set model to `Opus 5.6` for this session only',
  'model claude-haiku-4-5': 'Set model to `Haiku 4.5` for this session only · Ultracode off for this model',
  'model nope': "Model 'nope' not found",
  'effort high': 'Set effort level to high (this session only): Comprehensive implementation',
  'effort huge': 'Unknown option: huge. Options: low, medium, high, xhigh, max, auto, ultracode [on|off]',
  'effort auto': 'Effort level set to auto (this session only)',
  'effort ultracode on': 'Ultracode on (this session only): dynamic workflows on every task. Effort stays medium.',
  'effort ultracode off': 'Ultracode off. Effort stays medium.',
}
const NOT_THERE = "Ultracode isn't available on claude-haiku-4-5. Options: low, medium, high, xhigh, max, auto"

const sleep = async () => undefined

const session = (models: string[], answers = ANSWERS) => {
  const commands: string[] = []
  return {
    commands,
    run: async (command: string, args: string) => (commands.push(`${command} ${args}`), answers[`${command} ${args}`]),
    model: async () => (models.length > 1 ? models.shift() : models[0]) ?? '',
  }
}

describe('a choice from the phone', () => {
  test('is carried out with the commands of Claude Code, the model first', async () => {
    const { commands, run, model } = session(['claude-haiku-5-5', 'claude-haiku-5-5', 'claude-opus-5-6[1m]'])
    const done = await carryOut({ id: '1', model: 'best', expected: 'claude-opus-5-6', effort: 'high', ultracode: true }, run, model, sleep)
    expect(commands).toEqual(['model best', 'effort high', 'effort ultracode on'])
    expect(done).toEqual({ changed: { effort: 'high', ultracode: true } })
  })

  test('says what did not work', async () => {
    const { run, model } = session(['claude-haiku-4-5'], { ...ANSWERS, 'effort ultracode on': NOT_THERE })
    const done = await carryOut({ id: '1', model: 'nope', effort: 'huge', ultracode: true }, run, model, sleep)
    expect(done.changed).toEqual({})
    expect(done.problem).toEqual(`Model değişmedi: ${ANSWERS['model nope']} Efor değişmedi: ${ANSWERS['effort huge']} Ultracode değişmedi: ${NOT_THERE}`)
    const failed = await carryOut({ id: '1', model: 'opus' }, () => Promise.reject(new Error('nope')), async () => '', sleep)
    expect(failed.problem).toEqual('Model değişmedi: nope')
  })

  test('says it in English too', inEnglish(async () => {
    const { run, model } = session(['claude-haiku-4-5'])
    const { problem } = await carryOut({ id: '1', model: 'nope', effort: 'huge' }, run, model, sleep)
    expect(problem).toEqual(`The model didn't change: ${ANSWERS['model nope']} The effort didn't change: ${ANSWERS['effort huge']}`)
  }))

  test('a model without Ultracode ends it', async () => {
    const { run, model } = session(['claude-opus-5-6', 'claude-haiku-4-5'])
    expect(await carryOut({ id: '1', model: 'claude-haiku-4-5' }, run, model, sleep)).toEqual({ changed: { ultracode: false } })
  })
})

test('what is typed on the Mac counts too', async () => {
  const typed = (line: string, text = ANSWERS[line]) => changeIn(line.split(' ')[0] ?? '', line.split(' ').slice(1).join(' '), text)
  expect(typed('effort ultracode on')).toEqual({ ultracode: true })
  expect(typed('effort ultracode', ANSWERS['effort ultracode on'])).toEqual({ ultracode: true })
  expect(typed('effort ultracode off')).toEqual({ ultracode: false })
  expect(typed('effort ultracode on', NOT_THERE)).toEqual(undefined)
  expect(typed('effort high')).toEqual({ effort: 'high' })
  expect(typed('effort huge')).toEqual(undefined)
  expect(typed('effort auto')).toEqual(undefined)
  expect(typed('model best')).toEqual({})
  expect(typed('model claude-haiku-4-5')).toEqual({ ultracode: false })
  expect(ultracodeIn('ultra_effort_enter')).toEqual(true)
  expect(ultracodeIn('ultra_effort_exit')).toEqual(false)
  expect(ultracodeIn('todo_reminder')).toEqual(undefined)
})
