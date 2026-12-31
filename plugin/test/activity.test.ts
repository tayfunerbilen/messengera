import { describe, expect, test } from 'claude-code/testing'

import { activityText, Doing, thinking, stepOf, type Activity } from '../hooks/activity'
import { commandIn, isRefused, outputOf } from '../hooks/commands'
import { Live } from '../hooks/live'
import { Reporter } from '../hooks/reporter'
import { Clock, settled } from './clock'
import { inEnglish } from './speaking'

describe('the grey line', () => {
  const rows: [text: string, tools: string[]][] = [
    ['Dosyalara bakıyor', ['Read', 'Grep', 'Glob', 'LSP']],
    ['Dosyaları düzenliyor', ['Edit', 'Write', 'NotebookEdit']],
    ['İnternette araştırıyor', ['WebSearch', 'WebFetch', 'mcp__Claude_Browser__navigate', 'mcp__claude-in-chrome__computer', 'mcp__playwright__click']],
    ['Yardımcıları çalışıyor', ['Agent']],
    ['Komut çalıştırıyor', ['Bash']],
    ['Bir araç kullanıyor', ['TodoWrite', 'mcp__callme__send_files', 'mcp__slack__send']],
  ]
  for (const [text, names] of rows) for (const name of names) test(name, () => expect(activityText([{ name, input: {} }])).toEqual({ text, tool: name }))
  test('no tool', () => expect(activityText([])).toEqual({ text: thinking() }))

  const says = (description: unknown, name = 'Bash') => activityText([{ name, input: { command: 'npm run build', description } }]).text
  test('Claude\'s own words', () => {
    expect(says('Testleri çalıştır')).toBe('Şu an: Testleri çalıştır')
    expect(says('  Bağımlılıkları\n kur. ')).toBe('Şu an: Bağımlılıkları kur')
    expect(says('Testler', 'Agent')).toBe('Şu an: Testler')
    for (const words of ['Kırmızı düğmeyi ekle', 'Kaldırmış olduğu satırları geri koy', 'Suçlu satırı bul', 'Kapıların rengini değiştir']) expect(says(words)).toBe(`Şu an: ${words}`)
    expect(says('İnternetten paketi indir')).toBe('Şu an: İnternetten paketi indir')
    expect(says('Sonuçları karşılaştır, sonra 3 dosyayı düzelt')).toBe('Şu an: Sonuçları karşılaştır, sonra 3 dosyayı düzelt')
  })
  test('the first word of the command is no word for people', () => {
    expect(activityText([{ name: 'Bash', input: { command: 'dağıt üretim', description: 'Dağıt üretim' } }]).text).toBe('Komut çalıştırıyor')
  })
  test('a long one ends at a word', () => {
    const text = says('Uygulamanın bütün ekranlarını tek tek açıp her birinin görüntüsünü al ve karşılaştır')
    expect(text).toBe('Şu an: Uygulamanın bütün ekranlarını tek tek açıp her birinin…')
    expect(text.length).toBeLessThan(7 + 61)
  })
  test('of several tools the first with words, else the first', () => {
    expect(activityText([{ name: 'Read' }, { name: 'Bash', input: { description: 'Sunucuyu başlat' } }])).toEqual({ text: 'Şu an: Sunucuyu başlat', tool: 'Bash' })
    expect(activityText([{ name: 'Read' }, { name: 'Bash', input: { description: 'Run the tests' } }])).toEqual({ text: 'Dosyalara bakıyor', tool: 'Read' })
  })

  const refused = [
    'src/index.ts dosyasını aç', 'C:\\Users klasörünü aç', '~ altını listele', 'cat $HOME çalıştır', '`ls` çalıştır', 'a=b yap', 'çıktı | süz', 'x > y yaz', '{a} gör', 'biri@ornek.com adresine yaz',
    'https://ornek.com sayfasını aç', 'ornek.com sayfasını aç', 'localhost sunucusunu aç', '192.168.1.20 cihazına bağlan', 'sunucuyu :8080 ile aç',
    'sk-ant-api03-abcdefghijklmnop anahtarını dene', 'ghp_16C7e42F292c6912E7 anahtarını dene', 'çokuzunbirkelimeçokuzunbirkelime yaz',
    'git push origin main', 'rm -rf dist', 'npm test', 'kill 4312', 'psql prod', 'Git deposunu gönder', 'dağıtımı --force ile yap', 'secrets.env dosyasına bakıyor', '.env dosyasını oku', 'index.ts dosyasını düzenle',
    'Parolayı hunter2 yapıyor', 'ŞİFREYİ değiştir', 'Yeni sifreyi dosyaya yaz', 'API anahtarını dene', 'Token değerini yenile', 'Gizli ayarları oku', 'MAX_SIZE değerini büyüt', 'make clean', 'Import similar modules',
    'Run the tests', 'Install dependencies', 'Show git status', 'List files', 'Check types and lint', '', '...', 42, undefined,
  ]
  for (const description of refused) test(`never on the phone: ${String(description)}`, () => expect(says(description)).toBe('Komut çalıştırıyor'))
})

describe('the grey line in English', () => {
  const says = (description: string, command = 'npm run build', name = 'Bash') => activityText([{ name, input: { command, description } }]).text
  const shown: [description: string, line: string][] = [
    ['Run the tests', 'Right now: Running the tests'],
    ['Install dependencies.', 'Right now: Installing dependencies'],
    ['Compare the results, then fix 3 files', 'Right now: Comparing the results, then fix 3 files'],
    ['Create a new page', 'Right now: Creating a new page'],
    ['See which tests fail', 'Right now: Seeing which tests fail'],
    ['Checking types', 'Right now: Checking types'],
    ['Review of the login page', 'Right now: Review of the login page'],
  ]
  for (const [description, line] of shown) test(description, inEnglish(() => expect(says(description)).toBe(line)))
  test('a description that shares a word with its command', inEnglish(() => expect(says('Find large files', 'find . -size +10M')).toBe('Right now: Finding large files')))
  test('a long one ends at a word', inEnglish(() => expect(says('Open every screen of the app one by one, take a picture of each and compare them')).toBe('Right now: Opening every screen of the app one by one, take a picture…')))

  for (const description of [
    'git push origin main', 'rm -rf dist', 'npm test', 'kill 4312', 'psql prod', 'make clean', 'swift build', 'docker compose up', 'open Safari', 'Tests', 'Run npm install', 'Show git status',
    'Open src/index.ts', 'Edit index.ts', 'Read .env', 'Open https://example.com', 'Write to bob@example.com', 'Connect to 192.168.1.20', 'Set A=b',
    'Change the password to hunter2', 'Log in as admin with hunter2', 'Try the API key', 'Refresh the token', 'Use sk-ant-api03-abcdefghijklmnop for the call', 'Testleri çalıştır', '',
  ]) test(`never on the phone: ${description}`, inEnglish(() => expect(says(description, 'open Safari')).toBe('Running a command')))

  test('the general words', inEnglish(() => {
    const names = ['Read', 'Edit', 'WebFetch', 'Agent', 'Bash', 'mcp__slack__send']
    expect(names.map(name => activityText([{ name }]).text)).toEqual(['Looking at files', 'Editing files', 'Searching the web', 'Helpers are working', 'Running a command', 'Using a tool'])
    expect(activityText([]).text).toBe('Thinking')
    expect([stepOf(1, 'Read', { file_path: '/a/b.md' })?.text, stepOf(1, 'Read', {}, true)?.text, stepOf(1, 'mcp__x__y', {}, true)?.text]).toEqual(['Reading a file', 'Read a file', 'Used a tool'])
  }))
})

test('of several things that are true the most important one shows, and nothing stays when all are over', () => {
  const clock = new Clock()
  const doing = new Doing(() => undefined, clock.now)
  expect(doing.now().phase).toBe('idle')
  doing.begin('working', { text: thinking() })
  doing.begin('writing')
  doing.begin('waitingAtMac', { cause: 'permission' })
  doing.begin('waitingForYou')
  const shown = []
  for (const phase of ['waitingForYou', 'waitingAtMac', 'writing', 'working'] as const) {
    shown.push(doing.now().phase)
    doing.end(phase)
  }
  expect(shown).toEqual(['waitingForYou', 'waitingAtMac', 'writing', 'working'])
  clock.time += 5_000
  expect(doing.now()).toEqual({ phase: 'idle', since: clock.time - 5_000 })
})

test('a limit is over by itself, and the same step keeps its beginning', () => {
  const clock = new Clock()
  const doing = new Doing(() => undefined, clock.now)
  doing.begin('limited', { until: clock.time + 10 })
  expect(doing.now().phase).toBe('limited')
  clock.time += 11
  expect(doing.now().phase).toBe('idle')
  doing.begin('working', { text: thinking() })
  const { since } = doing.now()
  clock.time += 5
  doing.begin('working', { text: thinking() })
  expect(doing.now().since).toBe(since)
})

/** What the service got, with the seconds since the start. */
function reporting(takes: () => boolean | Promise<boolean> = () => true) {
  const clock = new Clock()
  const begin = clock.time
  const sent: [second: number, what: string][] = []
  let activity: Activity = { phase: 'idle', since: 0 }
  const reporter = new Reporter(() => activity, async a => {
    sent.push([(clock.time - begin) / 1_000, a.text ?? a.phase])
    return takes()
  }, clock.now)
  const now = (phase: Activity['phase'], text?: string) => {
    activity = { phase, since: clock.time, ...(text && { text }) }
    reporter.look()
  }
  return { clock, sent, reporter, now, start: () => reporter.start(clock.after) }
}

describe('reports to the service', () => {
  test('one at the start, also when nothing goes on, and no more while idle', async () => {
    const { clock, sent, start } = reporting()
    start()
    await clock.pass(600_000)
    expect(sent).toEqual([[0, 'idle']])
  })

  test('at most one in a second and a half, and the newest one wins', async () => {
    const { clock, sent, start, now } = reporting()
    start()
    await clock.pass(100)
    now('working', 'a')
    now('writing')
    await clock.pass(200)
    now('idle')
    await clock.pass(5_000)
    expect(sent).toEqual([[0, 'idle'], [1.5, 'idle']])
  })

  test('a step that is over in a moment does not change the line', async () => {
    const { clock, sent, start, now } = reporting()
    now('working', 'Düşünüyor')
    start()
    await clock.pass(10_000)
    now('working', 'Dosyalara bakıyor')
    await clock.pass(1_000)
    now('working', 'Düşünüyor')
    await clock.pass(1_000)
    now('working', 'Komut çalıştırıyor')
    await clock.pass(5_000)
    expect(sent.map(s => s[1])).toEqual(['Düşünüyor', 'Komut çalıştırıyor'])
    expect(sent[1]![0]).toBe(13.5)
  })

  test('a turn right after another one shows no rest between them', async () => {
    const { clock, sent, start, now } = reporting()
    now('working', 'Komut çalıştırıyor')
    start()
    await clock.pass(10_000)
    now('idle')
    await clock.pass(50)
    now('working', 'Düşünüyor')
    await clock.pass(5_000)
    expect(sent.map(s => s[1])).toEqual(['Komut çalıştırıyor', 'Düşünüyor'])
  })

  test('many short steps do not freeze the line', async () => {
    const { clock, sent, start, now } = reporting()
    now('working', 'Düşünüyor')
    start()
    await clock.pass(10_000)
    for (let i = 0; i < 12; i++) {
      now('working', `adım ${i}`)
      await clock.pass(1_000)
    }
    expect(sent.length).toBeGreaterThan(1)
  })

  test('renewed each minute while something goes on', async () => {
    const { clock, sent, start, now } = reporting()
    now('working', 'Düşünüyor')
    start()
    await clock.pass(185_000)
    expect(sent.map(s => s[0])).toEqual([0, 60, 120, 180])
    now('idle')
    await clock.pass(200_000)
    expect(sent.at(-1)).toEqual([185.3, 'idle'])
  })

  test('the end is told again until the service has it', async () => {
    let fails = 7
    const { clock, sent, start, now } = reporting(() => fails-- <= 0)
    now('working', 'Düşünüyor')
    start()
    await clock.pass(500)
    now('idle')
    await clock.pass(200_000)
    expect(sent.map(s => s[0])).toEqual([0, 1, 3, 8, 18, 38, 58, 78])
    expect(sent.at(-1)![1]).toBe('idle')
  })

  test('a service that forgot everything hears it again, also while a report is under way', async () => {
    let finish: ((isTaken: boolean) => void) | undefined
    const { clock, sent, start, reporter } = reporting(() => new Promise<boolean>(resolve => (finish = resolve)))
    start()
    await settled()
    reporter.again()
    finish!(true)
    await clock.pass(2_000)
    expect(sent.length).toBe(2)
  })
})

describe('the three dots', () => {
  function writing() {
    const clock = new Clock()
    let outbox: Promise<unknown> = Promise.resolve()
    const live = new Live(async () => true, () => outbox, clock.now)
    live.bind(clock.after)
    const phase = () => live.doing.now().phase
    return { clock, live, phase, hold: () => { let free!: () => void; outbox = new Promise<void>(r => (free = r)); return free } }
  }
  const text = { kind: 'text', text: 'Merhaba', index: 0 } as const

  test('from the first word until the last bubble is out', async () => {
    const { live, phase, hold } = writing()
    live.turnStarted()
    live.stepStarted()
    expect(phase()).toBe('working')
    live.chunk({ kind: 'text', text: ' ', index: 0 }, true)
    expect(phase()).toBe('working')
    live.chunk(text, true)
    expect(phase()).toBe('writing')
    const free = hold()
    live.stepEnded([])
    void live.turnEnded(false, () => true)
    await settled()
    expect(phase()).toBe('writing')
    free()
    await settled()
    expect(phase()).toBe('idle')
  })

  test('not for the Mac', () => {
    const { live, phase } = writing()
    live.turnStarted()
    live.stepStarted()
    live.chunk(text, false)
    expect(phase()).toBe('working')
  })

  test('a tool ends them', async () => {
    const { live, phase } = writing()
    live.turnStarted()
    live.stepStarted()
    live.chunk(text, true)
    live.stepEnded([{ name: 'Read', input: {} }])
    await settled()
    expect(live.doing.now()).toMatchObject({ phase: 'working', text: 'Dosyalara bakıyor' })
    live.toolsEnded()
    expect(live.doing.now().text).toBe(thinking())
    expect(phase()).toBe('working')
  })

  test('a service that is away holds them for twenty seconds only', async () => {
    const { clock, live, phase, hold } = writing()
    live.turnStarted()
    live.stepStarted()
    live.chunk(text, true)
    hold()
    live.stepEnded([])
    void live.turnEnded(false, () => true)
    await clock.pass(21_000)
    expect(phase()).toBe('idle')
  })

  test('silence ends them, and a word brings them back', async () => {
    const { clock, live, phase } = writing()
    live.turnStarted()
    live.stepStarted()
    await clock.pass(5_000)
    live.chunk(text, true)
    await clock.pass(14_000)
    expect(phase()).toBe('writing')
    await clock.pass(8_000)
    expect(live.doing.now()).toEqual({ phase: 'waitingForModel', since: clock.time - 22_000 })
    live.chunk(text, true)
    expect(phase()).toBe('writing')
  })

  test('a next turn keeps its own state when the end of the last one is late', async () => {
    const { live, phase, hold } = writing()
    live.turnStarted()
    live.stepStarted()
    live.chunk(text, true)
    const free = hold()
    let isOver = true
    void live.turnEnded(false, () => isOver)
    isOver = false
    live.turnStarted()
    free()
    await settled()
    expect(phase()).toBe('working')
  })
})

describe('the steps', () => {
  test('begin anew below each text of Claude and end with the turn', async () => {
    const live = new Live(async () => true, async () => undefined, () => 5)
    const groups = () => (live as unknown as { withSteps: (a: object) => { groups?: { after?: string; until?: number; steps: { text: string; isDone: boolean; toolUse?: string }[] }[] } }).withSteps({}).groups
    live.turnStarted()
    live.callBegan('t1', 'Read')
    live.stepEnded([{ name: 'Read', input: { file_path: '/a/b.ts' } }])
    expect(groups()).toMatchObject([{ steps: [{ text: 'Dosya okuyor', object: 'b.ts', isDone: false, toolUse: 't1' }] }])
    live.callEnded('t1', 'Read')
    live.said('m1')
    live.stepEnded([{ name: 'Bash', input: { command: 'ls', description: 'Dosyaları listeler' } }])
    expect(groups()).toMatchObject([{ until: 5, steps: [{ isDone: true }] }, { after: 'm1', steps: [{ text: 'Dosyaları listeler' }] }])
    await live.turnEnded(false, () => true)
    expect(groups()?.every(g => g.until === 5)).toBe(true)
  })
})

describe('a command from the phone', () => {
  test('is known by its slash, and a path is none', () => {
    expect(commandIn('/reload-plugins')).toEqual({ name: 'reload-plugins', args: '' })
    expect(commandIn(' /model  opus ')).toEqual({ name: 'model', args: 'opus' })
    expect(commandIn('/Users/a/b.ts dosyasına bak')).toBeUndefined()
    expect(commandIn('Bak: /model')).toBeUndefined()
    expect(isRefused('Clear')).toBe(true)
    expect(outputOf('\u001b[1mTamam\u001b[0m\n')).toEqual({ text: 'Tamam', isNote: true })
  })
})
