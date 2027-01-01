import { describe, expect, test } from 'claude-code/testing'

import { Doing, type Activity } from '../hooks/activity'
import { Live } from '../hooks/live'
import { Tasks } from '../hooks/tasks'
import './speaking'

const shell = (id: string, description: string, command = 'make') => ({ id, type: 'shell', status: 'running', description, command })

describe('what goes on in the background', () => {
  test('begins with the answer of the call', () => {
    const tasks = new Tasks(undefined, () => 5)
    tasks.called('Bash', { command: 'ls', description: 'Dosyaları listeler' }, { stdout: 'a' })
    tasks.called('Bash', { command: 'make', description: 'Uygulamayı derler' }, { backgroundTaskId: 'b1' })
    tasks.called('Bash', { command: 'make' }, { backgroundTaskId: 'b2' })
    tasks.called('Agent', { description: 'Hemen biten' }, { status: 'completed', agentId: 'a0' })
    tasks.called('Agent', { description: 'Ödeme ekranını inceler' }, { isAsync: true, agentId: 'a1' })
    tasks.called('Workflow', { script: '…' }, { taskId: 'w1', summary: 'Değişiklikleri inceler', workflowName: 'review' })
    tasks.called('TaskUpdate', {}, { taskId: '3' })
    expect(tasks.list).toEqual([
      { id: 'b1', kind: 'run', text: 'Uygulamayı derler', since: 5 },
      { id: 'b2', kind: 'run', text: 'Komut çalıştırıyor', since: 5 },
      { id: 'a1', kind: 'agent', text: 'Ödeme ekranını inceler', since: 5 },
      { id: 'w1', kind: 'workflow', text: 'Değişiklikleri inceler', since: 5 },
    ])
  })

  test('the end of a turn names all that is left, and never a command', () => {
    const tasks = new Tasks(undefined, () => 5)
    tasks.called('Bash', { command: 'make', description: 'Uygulamayı derler' }, { backgroundTaskId: 'b1' })
    tasks.called('Bash', { command: 'make', description: 'Biten iş' }, { backgroundTaskId: 'b2' })
    tasks.listed([shell('b1', 'Başka söz'), shell('b3', 'npm run dev', 'npm run dev'), { ...shell('b4', 'Duran'), status: 'completed' }])
    expect(tasks.list).toEqual([{ id: 'b1', kind: 'run', text: 'Uygulamayı derler', since: 5 }, { id: 'b3', kind: 'run', text: 'Komut çalıştırıyor' }])
  })

  test('ends with the notice, with TaskStop, and not with what a watch has seen', () => {
    const tasks = new Tasks()
    tasks.listed([shell('b1', 'Bir'), shell('b2', 'İki'), { id: 'm1', type: 'monitor', status: 'running', description: 'Üç' }])
    tasks.heard('<task-notification>\n<task-id>m1</task-id>\n<event>x</event>')
    tasks.heard('<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>')
    tasks.called('TaskStop', { task_id: 'b2' }, {})
    expect(tasks.list.map(task => task.id)).toEqual(['m1'])
  })

  test('helpers say what they do, and are gone when nobody runs them', () => {
    let now = 10_000, told = 0
    let due: (() => void) | undefined
    const tasks = new Tasks(() => (told += 1), () => now)
    tasks.bind((_, run) => ((due = run), { cancel: () => undefined }))
    tasks.helpers([{ id: 'a1', description: 'İnceler', startTime: 3 }])
    told = 0
    tasks.does('a1', 'Read', { file_path: '/x/iade.ts' })
    expect(tasks.list).toEqual([{ id: 'a1', kind: 'agent', text: 'İnceler', since: 3, now: 'Dosya okuyor iade.ts' }])
    tasks.does('a1', 'Grep', {})
    tasks.does('a1', 'Edit', { file_path: '/x/iade.ts' })
    tasks.does('unknown', 'Read', {})
    // The phone is not told of each.
    expect(told).toBe(1)
    now += 4_000
    due?.()
    expect([told, tasks.list[0]?.now]).toEqual([2, 'Dosya düzenliyor iade.ts'])
    tasks.helpers([])
    expect(tasks.isEmpty).toBe(true)
  })

  test('goes with every state but rest', async () => {
    const sent: Activity[] = []
    const live = new Live(async activity => (sent.push(activity), true), async () => undefined, () => 10_000, (doing: Doing) => doing.now())
    live.tasks.listed([shell('b1', 'Bir')])
    live.doing.begin('background')
    live.reporter.start(() => ({ cancel: () => undefined }))
    await Promise.resolve()
    expect(sent.map(a => [a.phase, a.tasks?.map(t => t.id)])).toEqual([['background', ['b1']]])
  })
})
