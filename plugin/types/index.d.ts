/** A question that a turn ended with, and how often it was put on the phone. */
export type Unanswered = {
  draft: { kind: 'stopped'; title: string; summary: string; prompt: string; detail: string; newDetail?: string }
  timesAsked: number
  /** Claude did not write the question: a small model found out what it waits for. */
  isGuessed?: boolean
}

/** A finished turn whose end has not reached the phone yet. */
export type EndedTurn = {
  turn: number
  answer: string
  /** The end of the answer, held back because it asks something: "" when all of it was sent, missing when the user is not on the phone. */
  held?: string
  /** The last bubble, until the service has it. */
  last?: string
  /** A question of this turn went to the phone already. */
  isAsked: boolean
}

/** A chat message from the phone, with the text the session gets. `delivered` is set once it is known whether the session took it. */
export type CallmeMessage = { id: string; text: string; delivered?: boolean }

declare module 'claude-code' {
  interface PluginState {
    callme: {
      /** `/callme on` is active. Kept with the conversation, so a resume brings it back. */
      isOn: boolean
      /** The open `stopped` request, so a reload goes on waiting for it. `unanswered` is missing when it asks nothing. */
      stopped: { requestId: string; question?: string; unanswered?: Unanswered } | null
      /** The user's last word came from the phone, so Claude's answers go there too. A prompt typed on the Mac ends it. */
      isOnPhone: boolean
      /** The turn that has just ended, so a reload does not lose its last words or its question. */
      ended: EndedTurn | null
      /** The latest chat messages, so that none is submitted twice, also after a reload. */
      received: CallmeMessage[]
    }
  }
}
