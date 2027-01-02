/** A question that a turn ended with, and how often it was put on the phone. */
export type Unanswered = {
  draft: { kind: 'stopped'; title: string; summary: string; prompt: string; detail: string; newDetail?: string; quiet?: true }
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
  /** The last bubble, until the service has it. With the same id it can be sent again without appearing twice. Version 0.5.0 kept the text alone. */
  last?: { messageId: string; text: string } | string
  /** A question of this turn went to the phone already. */
  isAsked: boolean
}

/** Words from the phone. Once they are settled only the id and `delivered` stay: Claude has read them, or never will. */
export type CallmeMessage = {
  id: string
  /** What the session gets, word for word. */
  text?: string
  /** What it gets when this has to be tried again later. Missing when it is the same. */
  later?: string
  /** When it was written, in milliseconds since 1970. */
  at?: number
  isAlone?: true
  isOwn?: true
  isFromPlugin?: true
  /** It is in the conversation, but Claude has not begun to answer since. */
  isEntered?: true
  delivered?: boolean
}

declare module 'claude-code' {
  interface PluginState {
    callme: {
      /** `/callme on` is active. Kept with the conversation, so a resume brings it back. */
      isOn: boolean
      /**
       * The open `stopped` request, so a reload goes on waiting for it. `unanswered` is missing when it asks nothing.
       * `isCut`: asked by the process before this one, in a call or at the end of a turn.
       */
      stopped: { requestId: string; question?: string; unanswered?: Unanswered; isCut?: true } | null
      /** Missing in a new process. */
      isStarted: boolean
      /** The user's last word came from the phone, so Claude's answers go there too. A prompt typed on the Mac ends it. */
      isOnPhone: boolean
      /** The turn that has just ended, so a reload does not lose its last words or its question. */
      ended: EndedTurn | null
      /** The latest words from the phone, so that none is lost or submitted twice. Kept with the conversation. */
      received: CallmeMessage[]
      /** Those that Claude Code holds in its queue now. Survives a reload of the plugin, but not the process, just like that queue. */
      queued: string[] | null
      /** The turn of the main conversation that runs, so a reload in the middle knows it. */
      turn: string | null
      /** A slash command from the phone that waits or runs. `/reload-plugins` ends the copy of this plugin that started it. */
      command: { id: string; name: string } | null
      /** What goes on in the background, so a reload does not forget it. Not kept for a new process: nothing of it lives on there. */
      tasks: { id: string; kind: 'run' | 'agent' | 'workflow' | 'watch' | 'other'; text: string; since?: number }[]
      /** What Claude works with, as far as it is known. Not kept for a new process: that one begins with its own. */
      tuning: { model?: string; effort?: string; ultracode?: boolean } | null
      /** The one that the rules named which Claude has read. Missing before version 0.12: Turkish. Kept with the conversation. */
      language: 'en' | 'tr'
      /** Simulators with a yes of the user, the last used one at the end. Not kept for a new process, and no other session gets anything from it. */
      simulators: { sessionId: string; granted: { id: string; name: string }[] } | null
      /** The ids of all simulators the user was ever asked about here: nothing but a yes may let anything use them. Kept with the conversation. */
      askedSimulators: string[]
      /** A usage limit whose end is known. `isOwed`: it ended a turn before the user's words got an answer. Kept with the conversation. */
      limit: { until: number; since: number; isOwed?: boolean } | null
    }
  }
}
