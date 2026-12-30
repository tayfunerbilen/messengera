import type { TurnStepChunk } from 'claude-code'

/** After the first bubble of a turn, shorter paragraphs share one: nobody wants ten notifications for one answer. */
const SHORTEST = 200
/** A list longer than this goes on in the next bubble, so that nobody waits for all of it. */
const LONG_LIST = 600
/** The same for a single paragraph, at the end of a sentence. */
const LONG_PARAGRAPH = 800

/** Three backticks that close on their own line are code within a sentence. */
const FENCE = /^\s*(`{3,}(?=[^`]*$)|~{3,})/
const HEADING = /^\s{0,3}#{1,6}\s/
const LIST_ITEM = /^\s*([-*+•]|\d{1,3}[.)])\s/
const TOP_ITEM = /^([-*+•]|\d{1,3}[.)])\s/
const TABLE_ROW = /^\s*\|/

const lastLine = (text: string) => text.slice(text.lastIndexOf('\n') + 1)
const introduces = (line: string) => HEADING.test(line) || /:\W*$/.test(line)

/** Whether the next paragraph belongs to the one above it: under a heading or a colon, in the same list or table. */
function belongsTogether(above: string, next: string) {
  const last = lastLine(above)
  const paragraph = above.slice(above.lastIndexOf('\n\n') + 1).trimStart()
  if (introduces(last)) return true
  if (LIST_ITEM.test(paragraph) || LIST_ITEM.test(last)) return LIST_ITEM.test(next) || /^\s{2,}/.test(next)
  return TABLE_ROW.test(last) && TABLE_ROW.test(next)
}

/** Where a long line can be cut: after the first sentence that ends beyond `from`, outside of code. */
function sentenceEnd(line: string, from: number): number | undefined {
  for (const end of line.matchAll(/[^\d\s][.!?…]["')»”]?\s+(?=\S)/g)) {
    const cut = end.index + end[0].length
    if (cut >= from && (line.slice(0, cut).split('`').length - 1) % 2 === 0) return cut
  }
  return undefined
}

/**
 * Cuts what Claude is writing into chat bubbles, as a person sends one thought after the other.
 * `add` returns the bubbles that are complete; `end` returns what is left.
 */
export class Bubbles {
  private text = ''

  /** The first bubble of a turn goes out however short it is. */
  constructor(public isFirst = true) {}

  add(piece: string): string[] {
    this.text += piece
    const done: string[] = []
    for (let cut = this.nextCut(); cut !== undefined; cut = this.nextCut()) {
      done.push(this.text.slice(0, cut).trim())
      this.text = this.text.slice(cut)
      this.isFirst = false
    }
    return done
  }

  end(): string {
    const rest = this.text.trim()
    this.text = ''
    if (rest) this.isFirst = false
    return rest
  }

  private nextCut(): number | undefined {
    let fence: string | undefined
    let at = 0
    let blankAt: number | undefined
    while (at < this.text.length) {
      const newline = this.text.indexOf('\n', at)
      const line = this.text.slice(at, newline < 0 ? undefined : newline)
      // The beginning of a line that is still being written does not tell yet what it will be.
      if (newline < 0 && line.trim().length < 5) return undefined
      if (fence === undefined && !line.trim()) blankAt ??= at
      else {
        if (fence === undefined) {
          const above = this.text.slice(0, blankAt ?? at).trimEnd()
          if (blankAt !== undefined && above.trim() && (this.isFirst || above.length >= SHORTEST) && !belongsTogether(above, line)) return blankAt
          if (TOP_ITEM.test(line) && above.length >= LONG_LIST && !introduces(lastLine(above))) return at
          blankAt = undefined
        }
        const mark = FENCE.exec(line)?.[1]
        if (mark !== undefined) {
          if (fence === undefined) fence = mark
          else if (mark[0] === fence[0] && mark.length >= fence.length && line.trim() === mark) fence = undefined
        } else if (fence === undefined && !TABLE_ROW.test(line) && !HEADING.test(line)) {
          const cut = sentenceEnd(line, LONG_PARAGRAPH - at)
          if (cut !== undefined) return at + cut
        }
      }
      if (newline < 0) return undefined
      at = newline + 1
    }
    return undefined
  }
}

const bare = (text: string) => text.replace(/\s+/g, '')

/**
 * The text of one model request on its way into bubbles. When the connection breaks, Claude Code asks again within
 * the same request and the answer begins anew. From then on nothing is sent until the whole answer is known.
 */
export class StepText {
  private seen = ''
  private sent = new Set<string>()
  private block: number | undefined
  private engineChunks = 0
  private isRestarted = false
  private readonly wasFirst: boolean

  constructor(private readonly bubbles: Bubbles) {
    this.wasFirst = bubbles.isFirst
  }

  /** The bubbles that this piece completes. */
  add(chunk: TurnStepChunk): string[] {
    if (chunk.kind === 'engine') this.engineChunks += 1
    if (chunk.kind !== 'text' && chunk.kind !== 'thinking' && chunk.kind !== 'tool') return []
    const before = this.block
    // One engine chunk within a block is a sign of life of the server; a new answer brings its envelope and the start of its block.
    if (this.seen && before !== undefined && (chunk.index < before || (chunk.index === before && this.engineChunks > 1))) this.isRestarted = true
    this.block = chunk.index
    this.engineChunks = 0
    if (this.isRestarted || chunk.kind === 'thinking') return []
    if (chunk.kind === 'tool') return this.note([this.bubbles.end()])
    // A block of its own is a paragraph of its own.
    const text = (this.seen && before !== chunk.index ? '\n\n' : '') + chunk.text
    this.seen += text
    return this.note(this.bubbles.add(text))
  }

  /** `answer`: what Claude Code took as the text of the request in the end. Returns the bubbles that are still missing. */
  end(answer: string, hasTools: boolean): string[] {
    // The repeated request said nothing: what was left of the first one is not part of the conversation.
    if (!answer.trim() && hasTools && this.isRestarted) this.bubbles.end()
    if (!answer.trim() || bare(answer) === bare(this.seen)) return []
    this.bubbles.end()
    this.bubbles.isFirst = this.wasFirst
    const done = this.bubbles.add(answer)
    if (hasTools) done.push(this.bubbles.end())
    return this.note(done.filter(text => !this.sent.has(bare(text))))
  }

  private note(done: string[]) {
    const texts = done.filter(Boolean)
    for (const text of texts) this.sent.add(bare(text))
    return texts
  }
}
