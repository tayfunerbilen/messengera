import { describe, expect, test } from 'claude-code/testing'

import type { Outcome } from '../hooks/era'
import { callDraft, isPhonePicture, openQuestion, permissionDecision, permissionDraft, speakable, stoppedDraft, waitsPrompt, waitsVerdict, windowDraft } from '../hooks/requests'
import { asPrompt, CALL_USER, callResult, denial, fromPhone, RELAY, RULE, RULE_FOR_AGENTS, wroteInstead, wroteUnclear, wroteWhileBusy } from '../hooks/words'

const said = (verdict: Outcome['verdict'], more: Partial<Outcome> = {}): Outcome => ({ verdict, spoken: true, ...more })

describe('a turn that ends with a question', () => {
  const asks: [string, string][] = [
    ['Formu doldurdum.\n\nAhmet Bey\'e göndereyim mi?', 'Ahmet Bey\'e göndereyim mi?'],
    ['Two options:\n- **A**: fast\n- **B**: safe\n\nWhich one do you prefer?', 'Which one do you prefer?'],
    ['Tasarım hazır. Onaylarsan yayına alırım.', 'Onaylarsan yayına alırım.'],
    ['Bitti. `main` dalına göndermem için onayını bekliyorum.', 'main dalına göndermem için onayını bekliyorum.'],
    ['Let me know which one you want.', 'Let me know which one you want.'],
    ['Girişi yapınca haber ver.', 'Girişi yapınca haber ver.'],
    ['Hazır olunca haber verirsen başlarım.', 'Hazır olunca haber verirsen başlarım.'],
    ['Kısa bir açıklama gerekiyor, bana yaz.', 'Kısa bir açıklama gerekiyor, bana yaz.'],
    ['Giriş kodunu girince bana haber vermen yeterli.', 'Giriş kodunu girince bana haber vermen yeterli.'],
  ]
  for (const [answer, question] of asks) test(`asks: ${question}`, () => expect(openQuestion(answer)).toBe(question))

  const silent = [
    'Testler geçti, iş bitti.',
    'Neden yavaştı? Çünkü her satırda sorgu vardı.\n\nDüzelttim.\n\nTestler geçti.\nSüre yarıya indi.\nDeğişiklik kaydedildi.\nBaşka sorun yok.',
    'Hepsi tamam. Başka bir isteğin var mı?',
    'Üretim sürüyor, bitince haber vereceğim.',
    'Bitince haber veririm.',
    'Bu satır birazdan kendiliğinden kaybolmalı. Kaybolmazsa sohbetten çıkıp yeniden gir, yine duruyorsa bana yaz.',
    'İkisine kullanırken bakman yeterli, ters bir şey olursa bana yaz.',
    'İkinci kez sorarsa ya da yine ararsa bana yaz, o aramanın kaydına bakarım.',
    'Bir sorun varsa haber ver.',
    '"Şifreyi girince bana yaz" gibi gerçekten seni bekleyen durumları da kaçırmadı.',
    'Eklenti “onayını bekliyorum” sözünü görünce bunu soru sanmıştı.',
    'En son sana "İlk video hazır" diye haber vermeye çalışıyordu.',
    'It is live. Let me know if anything breaks.',
    'Done. Anything else?',
    'Eklenen kod:\n```ts\nconst a = b ? c : d\n// ok?\n```',
    'Adres: https://example.com/?a=1',
    '',
  ]
  for (const answer of silent) test(`does not ask: ${answer.slice(0, 40)}`, () => expect(openQuestion(answer)).toBeUndefined())

  test('the request can be read aloud and keeps the full text for the screen', () => {
    const answer = '## Durum\n\n**Form** hazır, `form.html` içinde.\n\n[Önizleme](https://x.y/z)\n\nGöndereyim mi?'
    const draft = stoppedDraft(answer, 'Göndereyim mi?')
    expect(draft.summary).toBe('Durum Form hazır, form.html içinde. Önizleme Göndereyim mi?')
    expect(draft.detail).toBe(answer)
    expect(draft.kind).toBe('stopped')
  })

  test('a long answer is shortened for the ear', () => {
    expect((stoppedDraft('kelime '.repeat(500), '?').summary ?? '').length).toBeLessThan(602)
  })
})

describe('a turn that waits without a question', () => {
  test('takes the question of the model, always as a question', () => {
    expect(waitsVerdict('{"waitsForUser": true, "question": "Anahtarı ekler misin?"}')).toBe('Anahtarı ekler misin?')
    expect(waitsVerdict('```json\n{"waitsForUser": true, "question": "Giriş yapman gerekiyor."}\n```')).toBe('Giriş yapman gerekiyor?')
  })
  for (const reply of ['{"waitsForUser": false, "question": "Devam edeyim mi?"}', '{"waitsForUser": true, "question": ""}', '{"waitsForUser": "true", "question": "a?"}', 'ok', ''])
    test(`stays silent: ${reply}`, () => expect(waitsVerdict(reply)).toBeUndefined())
  test('knows what the user said', () => {
    expect(waitsPrompt('Haberini bekliyorum.', 'İzleyip haber vereceğim.')).toContain('İzleyip haber vereceğim.')
    expect(waitsPrompt('Bitti.')).not.toContain('<user>')
  })
  test('sends only the end of a long message', () => expect(waitsPrompt(`${'a'.repeat(9_000)}SON`).length).toBeLessThan(8_000))
})

test('a window on the Mac names the server that asks', () => {
  expect(windowDraft({ server: 'form', message: 'Numaranı **yaz**' }).summary).toBe('form senden bilgi istiyor: Numaranı yaz')
  expect(windowDraft().summary).toContain('Buradan cevaplanamıyor')
})

test('speakable leaves names with underscores alone', () => {
  expect(speakable('`user_id` ve *önemli* bir __init__ dosyası | tablo')).toBe('user_id ve önemli bir init dosyası tablo')
  expect(speakable('snake_case_name kalır')).toBe('snake_case_name kalır')
})

describe('call_user', () => {
  test('resolves image paths and numbers the options', () => {
    const draft = callDraft(
      { title: 'Logo', summary: 'Üç logo hazır.', question: 'Hangisi?', images: ['a.png', '/tmp/b.png'], options: [{ label: 'Mavi' }, { label: 'Yeşil', detail: 'Sakin' }] },
      '/work',
    )
    expect(draft.images).toEqual(['/work/a.png', '/tmp/b.png'])
    expect(draft.choices).toEqual([{ id: '1', label: 'Mavi', detail: undefined }, { id: '2', label: 'Yeşil', detail: 'Sakin' }])
  })

  test('passes the words for the yes button on', () => {
    const input = { title: 'Form', summary: 'Hazır.', question: 'Göndereyim mi?' }
    expect(callDraft({ ...input, yes: 'Evet, gönder' }, '/work').yesLabel).toBe('Evet, gönder')
    expect(callDraft(input, '/work').yesLabel).toBeUndefined()
  })

  test('only a decision carries the relay tag', () => {
    for (const status of ['expired', 'cancelled', 'resolvedLocally', 'unavailable', 'lost'] as const) {
      expect(callResult({ status })).toContain('NOTHING IS APPROVED')
      expect(callResult({ status })).not.toContain(RELAY)
    }
    for (const verdict of ['allow', 'deny', 'answer', 'instruct'] as const) {
      expect(callResult({ status: 'decided', outcome: said(verdict, { text: 'tamam ama önce fiyatı düzelt' }) })).toContain('"tamam ama önce fiyatı düzelt"')
    }
  })

  test('only a call that never reached the phone was certainly not seen', () => {
    expect(callResult({ status: 'unavailable' })).toContain('has not seen')
    expect(callResult({ status: 'lost' })).not.toContain('has not seen')
  })

  test('words that could belong to several questions approve none', () => {
    expect(wroteUnclear('evet gönder')).toContain('"evet gönder"')
    expect(wroteUnclear('evet gönder')).toContain('NOTHING IS APPROVED')
    expect(wroteUnclear('evet gönder')).not.toContain(RELAY)
  })

  test('an approval is not reported for any other verdict', () => {
    expect(callResult({ status: 'decided', outcome: said('allow') })).toContain('APPROVED')
    for (const verdict of ['deny', 'answer', 'instruct'] as const) {
      expect(callResult({ status: 'decided', outcome: said(verdict, { text: 'x' }) })).not.toContain('APPROVED')
    }
  })

  test('the description fits into what the model is sent', () => {
    expect(CALL_USER.description.length).toBeLessThan(4096)
    expect(RULE).toContain(RELAY)
  })
})

describe('permission', () => {
  const bash = { command: 'rm -rf build', description: 'Delete the build folder' }

  test('shows the exact command and passes the input on for the risk', () => {
    const draft = permissionDraft('Bash', bash)
    expect(draft.detail).toBe('rm -rf build')
    expect(draft.toolInput).toEqual(bash)
    expect(draft.summary).toBe('Amacı: Delete the build folder.')
    expect(permissionDraft('mcp__gmail__send', {}).summary).toBeUndefined()
    expect(permissionDraft('Edit', { file_path: '/a/b.ts' }).summary).toBeUndefined()
  })

  test('a very long file is clipped with a note', () => {
    const detail = permissionDraft('Write', { file_path: '/a/b.txt', content: 'x'.repeat(50_000) }).detail ?? ''
    expect(detail.length).toBeLessThan(20_100)
    expect(detail).toContain('karakter daha var')
  })

  test('decisions', () => {
    expect(permissionDecision('Bash', bash, said('allow'))).toEqual({ behavior: 'allow' })
    const no = permissionDecision('Bash', bash, said('deny', { text: 'sakın silme' }))
    expect(no?.behavior).toBe('deny')
    expect(no?.behavior === 'deny' && no.message).toContain('"sakın silme"')
    expect(permissionDecision('Bash', bash, said('instruct', { text: 'dist klasörünü sil' }))?.behavior).toBe('deny')
    // An answer that says nothing about the permission leaves the dialog open.
    expect(permissionDecision('Bash', bash, said('answer'))).toBeUndefined()
  })

  test('a plan is approved with its own input', () => {
    const input = { plan: '# Plan', planFilePath: '/p.md' }
    const draft = permissionDraft('ExitPlanMode', input)
    expect(draft.detail).toBe('# Plan')
    expect(draft.prompt).toBe('Planı onaylıyor musun?')
    expect(draft.summary).toBeUndefined()
    expect(permissionDecision('ExitPlanMode', input, said('allow'))).toEqual({ behavior: 'allow', updatedInput: input })
    expect(permissionDecision('ExitPlanMode', input, said('instruct', { text: 'testleri de ekle' }))?.behavior).toBe('deny')
  })
})

describe('AskUserQuestion', () => {
  const one = { questions: [{ question: 'Hangi renk?', header: 'Renk', options: [{ label: 'Mavi' }, { label: 'Yeşil' }], multiSelect: false }] }
  const two = { questions: [...one.questions, { question: 'Boy?', options: [{ label: 'S' }, { label: 'L' }], multiSelect: true }] }

  test('sends the questions and no sentence that only announces them', () => {
    expect(permissionDraft('AskUserQuestion', one)).toMatchObject({ prompt: 'Hangi renk?', title: 'Renk' })
    expect(permissionDraft('AskUserQuestion', two).prompt).toBe('Hangi renk?\nBoy?')
    for (const input of [one, two]) expect(permissionDraft('AskUserQuestion', input).summary).toBeUndefined()
  })

  test('answers are keyed by the question', () => {
    expect(permissionDecision('AskUserQuestion', two, said('answer', { answers: { 'Hangi renk?': ['Mavi'], 'Boy?': ['S', 'L'] } }))).toEqual({
      behavior: 'allow',
      updatedInput: { ...two, answers: { 'Hangi renk?': 'Mavi', 'Boy?': 'S, L' } },
    })
  })

  test('free words answer a single question', () => {
    expect(permissionDecision('AskUserQuestion', one, said('instruct', { text: 'turuncu olsun' }))).toEqual({
      behavior: 'allow',
      updatedInput: { ...one, answers: { 'Hangi renk?': 'turuncu olsun' } },
    })
  })

  test('a partial answer never becomes a full one', () => {
    expect(permissionDecision('AskUserQuestion', two, said('answer', { answers: { 'Hangi renk?': ['Mavi'] } }))).toBeUndefined()
    expect(permissionDecision('AskUserQuestion', two, said('instruct', { text: 'ikisine de sonra bakarız' }))?.behavior).toBe('deny')
    expect(permissionDecision('AskUserQuestion', one, said('deny', { text: 'hiçbiri' }))?.behavior).toBe('deny')
  })
})

test('the answer to a finished turn reads like a typed message', () => {
  expect(asPrompt(said('instruct', { text: ' önce testi çalıştır ' }))).toBe('önce testi çalıştır')
  expect(asPrompt(said('allow', { spoken: false }))).toBe('Evet, onaylıyorum.')
  expect(asPrompt(said('deny', { spoken: false }))).toBe('Hayır, onaylamıyorum.')
  expect(asPrompt(said('answer', { choiceLabel: 'Mavi' }))).toBe('Mavi')
  expect(asPrompt(said('answer'))).toBeUndefined()
})

test('an answer that could meet another question names its own', () => {
  const question = 'Göndereyim mi?'
  expect(asPrompt(said('allow'), question)).toBe('“Göndereyim mi?” soruna cevabım: Evet, onaylıyorum.')
  expect(asPrompt(said('deny'), question)).toBe('“Göndereyim mi?” soruna cevabım: Hayır, onaylamıyorum.')
  expect(asPrompt(said('instruct', { text: 'evet gönder' }), question)).toBe('evet gönder')
  expect(asPrompt(said('instruct', { text: 'evet gönder' }), question, true)).toBe('“Göndereyim mi?” soruna cevabım: evet gönder')
  expect(asPrompt(said('answer'), question, true)).toBeUndefined()
})

describe('a picture that the user sent from the phone', () => {
  const name = '0b8f6c1e-3a52-4d0e-9f3b-6f1f2a7c9d10.jpg'
  const reads = (path: unknown, tool = 'Read', home: string | undefined = '/Users/a') => isPhonePicture(tool, { file_path: path }, home)

  test('may be read', () => expect(reads(`/Users/a/.era/inbox/${name}`)).toBe(true))

  const others: [string, unknown][] = [
    ['another folder of the service', `/Users/a/.era/files/${name}`],
    ['a secret above it', '/Users/a/.era/inbox/../secrets.json'],
    ['a detour back into it', `/Users/a/.era/inbox/../inbox/${name}`],
    ['a folder below it', `/Users/a/.era/inbox/x/${name}`],
    ['another name', '/Users/a/.era/inbox/notlar.jpg'],
    ['another kind of file', `/Users/a/.era/inbox/${name}.txt`],
    ['a second line', `/Users/a/.era/inbox/${name}\n`],
    ['a relative path', `.era/inbox/${name}`],
    ['the folder of somebody else', `/Users/b/.era/inbox/${name}`],
    ['the folder itself', '/Users/a/.era/inbox/'],
    ['no path', undefined],
  ]
  for (const [what, path] of others) test(`does not open ${what}`, () => expect(reads(path)).toBe(false))
  test('is not a leave to write', () => expect(reads(`/Users/a/.era/inbox/${name}`, 'Write')).toBe(false))
  test('needs a known home', () => expect(isPhonePicture('Read', { file_path: `undefined/.era/inbox/${name}` }, undefined)).toBe(false))
})

describe('what was read out in a call and confirmed', () => {
  const note = '[Telefonda okundu ve kullanıcı onayladı: “Eski tabloyu siliyorum.”]'
  const text = `Evet. ${note}`
  const isApproval = 'This IS their approval'

  test('reaches Claude with every answer, as an approval', () => {
    const answers = [
      ...(['allow', 'deny', 'answer', 'instruct'] as const).map(verdict => callResult({ status: 'decided', outcome: said(verdict, { text }) })),
      ...(['permission', 'plan', 'question'] as const).map(what => denial(said('instruct', { text }), what)),
    ]
    for (const answer of answers) {
      expect(answer).toContain(note)
      expect(answer).toContain(isApproval)
    }
    const refused = permissionDecision('Bash', { command: 'ls' }, said('deny', { text }))
    expect(refused?.behavior === 'deny' && refused.message).toContain(note)
  })

  test('is the prompt after a finished turn, word for word', () => {
    expect(asPrompt(said('allow', { text }), 'Devam edeyim mi?')).toBe(text)
    expect(asPrompt(said('allow', { text }), 'Devam edeyim mi?', true)).toBe(`“Devam edeyim mi?” soruna cevabım: ${text}`)
    expect(fromPhone(text)).toContain(isApproval)
  })

  test('widens the approval of a call by exactly that', () => {
    expect(callResult({ status: 'decided', outcome: said('allow', { text }) })).toContain('and what the note quotes')
    expect(callResult({ status: 'decided', outcome: said('allow', { text: 'Evet.' }) })).toContain('and nothing beyond it')
  })

  test('stays approved when Claude reads it after its work', () => {
    expect(wroteWhileBusy(`[Telefonda söyledi] Eski tabloyu sil. ${note}`)).toContain('onayım yalnızca okunan işlem içindir')
    expect(wroteWhileBusy('[Telefonda söyledi] Rengi mavi yap.')).toContain('telefonda söyledim; sonradan sorduğun hiçbir şeye onay değildir')
    expect(wroteWhileBusy('rengi mavi yap')).toContain('telefondan yazdım; sonradan sorduğun hiçbir şeye onay değildir')
  })

  test('is known from the rule on', () => {
    for (const rule of [RULE, RULE_FOR_AGENTS]) expect(rule).toContain('[Telefonda okundu ve kullanıcı onayladı: ')
  })
})

describe('the notes of the service', () => {
  const notes = [
    ['[Telefonda söyledi] Testleri çalıştır.', 'said in a call'],
    ['[Sesli mesaj, yazıya döküldü] Testleri çalıştır.', 'a voice message'],
    ['[Şu mesajına cevap: “Bitti.”]\n\nTeşekkürler', 'quotes the message of yours'],
    ['[Daha önce yazdığım mesaja ek: “Bak.”]\n\nBir de şu', 'quotes an earlier message of the user'],
    ['Bu ne?\n\n[Telefondan 2 görsel gönderdim, dosyadan bak: /a.jpg, /b.jpg]', 'look at each with Read'],
    ['Kayıyor.\n\n[Telefondan 11 saniyelik bir video gönderdim. Videodan kareler, sırayla: /a.jpg. Videonun kendisi: /a.mp4]', 'take more frames'],
    ['Olur. [Onay yalnızca okunan işlem içindir; diğer riskli adımlar için ayrıca onay al.]', 'not other risky steps'],
  ] as const
  for (const [text, meaning] of notes) {
    test(`are explained beside the message: ${text.slice(0, 30)}`, () => {
      expect(fromPhone(text)).toContain(meaning)
      expect(wroteInstead(text)).toContain(meaning)
    })
  }
  test('cost nothing when there are none', () => expect(fromPhone('Selam').split('\n')).toHaveLength(1))
})
