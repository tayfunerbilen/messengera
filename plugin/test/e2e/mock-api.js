// A scripted Messages API, so Claude Code's own behaviour can be tested without a model.
// A prompt holding `MOCK [step, step, …]` is answered step by step. A step is
// {"text": "…"} or {"tool": "Bash", "input": {…}}, or a list of them for one reply; {"fail": "…"} is an API error,
// with "status" and "type" of another kind. {"silent": 5} waits that long before the first sign. {"text": "…", "stop": "refusal"} ends for that reason.
// {"text": "…", "slow": 5} takes that many seconds to write its text.
// {"text": "…", "slow": 5, "cut": 200} breaks the connection after that many characters, the first time.
// Every request is written to $MOCK_DIR/req-<n>.json.
const http = require('http')
const fs = require('fs')
const dir = process.env.MOCK_DIR
let count = 0
const broken = new Set()

const textOf = m => (typeof m.content === 'string' ? m.content : m.content.filter(b => b.type === 'text').map(b => b.text).join('\n'))

function steps(text) {
  const start = text.indexOf('MOCK [')
  if (start < 0) return undefined
  for (let end = text.length; end > start; end = text.lastIndexOf(']', end - 1)) {
    try { return JSON.parse(text.slice(start + 5, end + 1)) } catch {}
    if (end <= 0) break
  }
}

function reply(messages) {
  for (let i = messages.length - 1; i >= 0; i--) {
    if (messages[i].role !== 'user') continue
    const script = steps(textOf(messages[i]))
    if (!script) {
      if (textOf(messages[i]).includes('SAY ')) return [{ text: 'ok' }]
      continue
    }
    const step = script[messages.slice(i).filter(m => m.role === 'assistant').length]
    return [step ?? { text: 'BITTI.' }].flat()
  }
  return [{ text: 'ok' }]
}

// The plugin's own question about a finished turn: a message that holds [bekler] waits for the user.
function verdict(messages) {
  const text = textOf(messages[messages.length - 1])
  if (text.includes('isSameMatter')) return JSON.stringify({ isSameMatter: text.split('<message>')[1].includes('[aynı]') })
  if (!text.includes('waitsForUser')) return 'ok'
  return JSON.stringify(text.includes('[bekler]') ? { waitsForUser: true, question: 'Anahtarı ekleyebilir misin?' } : { waitsForUser: false, question: '' })
}

http.createServer((req, res) => {
  let body = ''
  req.on('data', d => (body += d))
  req.on('end', async () => {
    if (!req.url.startsWith('/v1/messages')) { res.writeHead(404); return res.end('{}') }
    if (req.url.includes('count_tokens')) { res.writeHead(200, { 'content-type': 'application/json' }); return res.end('{"input_tokens":10}') }
    const j = JSON.parse(body)
    const n = ++count
    fs.writeFileSync(`${dir}/req-${String(n).padStart(3, '0')}.json`, JSON.stringify({ at: Date.now() / 1000, ...j }))
    const blocks = (j.tools?.length ?? 0) > 0 ? reply(j.messages) : [{ text: verdict(j.messages) }]
    const silent = blocks.find(b => b.silent)?.silent
    if (silent) await new Promise(done => setTimeout(done, silent * 1000))
    const { fail, status = 400, type: kind = 'invalid_request_error' } = blocks[0]
    if (fail) { res.writeHead(status, { 'content-type': 'application/json' }); return res.end(JSON.stringify({ type: 'error', error: { type: kind, message: fail } })) }
    const content = blocks.map((b, i) => (b.tool ? { type: 'tool_use', id: `toolu_${n}_${i}`, name: b.tool, input: b.input ?? {} } : { type: 'text', text: b.text ?? '' }))
    const slow = blocks.map(b => b.slow)
    const cut = blocks.find(b => b.cut && !broken.has(b.text))
    if (cut) broken.add(cut.text)
    const stop_reason = blocks.find(b => b.stop)?.stop ?? (content.some(b => b.type === 'tool_use') ? 'tool_use' : 'end_turn')
    const message = { id: `msg_${n}`, type: 'message', role: 'assistant', model: j.model, content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 10, output_tokens: 1 } }
    // Whatever is asked without a stream comes whole.
    if (!j.stream) { res.writeHead(200, { 'content-type': 'application/json' }); return res.end(JSON.stringify({ ...message, content, stop_reason })) }
    res.writeHead(200, { 'content-type': 'text/event-stream' })
    const send = (type, data) => res.write(`event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`)
    send('message_start', { message })
    for (const [index, b] of content.entries()) {
      send('content_block_start', { index, content_block: b.type === 'text' ? { type: 'text', text: '' } : { ...b, input: {} } })
      if (slow[index]) {
        const pieces = b.text.match(/[^]{1,12}/g)
        for (const [i, text] of pieces.slice(0, -1).entries()) {
          if (cut && i * 12 >= cut.cut) return void res.destroy()
          if (i % 3 === 2) send('ping', {})
          send('content_block_delta', { index, delta: { type: 'text_delta', text } })
          await new Promise(done => setTimeout(done, (slow[index] * 1000) / pieces.length))
        }
        send('content_block_delta', { index, delta: { type: 'text_delta', text: pieces.at(-1) } })
      } else send('content_block_delta', { index, delta: b.type === 'text' ? { type: 'text_delta', text: b.text } : { type: 'input_json_delta', partial_json: JSON.stringify(b.input) } })
      send('content_block_stop', { index })
    }
    send('message_delta', { delta: { stop_reason, stop_sequence: null }, usage: { output_tokens: 5 } })
    send('message_stop', {})
    res.end()
  })
}).listen(0, '127.0.0.1', function () { console.log(this.address().port) })
