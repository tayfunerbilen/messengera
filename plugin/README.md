# callme

Claude Code calls your iPhone when it needs you. Claude explains the situation out loud, you answer by voice or with a tap, and the session goes on from there.

This plugin is only the Claude Code side. The **Messengera** service on your Mac (the `era` command) and the iPhone app make the calls and hold the chat.

## Install

1. Set up the Messengera service and pair your phone: `era install`, then `era pair`. The [setup guide](../docs/SETUP.md) has every step.
2. Install the plugin, once:

   ```sh
   claude plugin marketplace add tayfunerbilen/messengera
   claude plugin install callme@messengera
   ```

To try your copy of the code in one session without installing it: `claude --plugin-dir /full/path/to/messengera/plugin`

The plugin looks for `era` in this order: the `ERA_BIN` environment variable, `~/.era/bin/era`, `~/.local/bin/era`, `/opt/homebrew/bin/era`.

## Use

| Command | What it does |
|---|---|
| `/callme on` | Turns calls on in this session. You can type it at any point. |
| `/callme off` | Turns them off and takes back any calls that are waiting. |
| `/callme status` | Shows whether calls are on, the service is running and a phone is paired. |
| `/callme here` | In the terminal: lets you answer a subagent's permission request here instead of on your phone. |

In Turkish, `/callme durum` and `/callme burada` do the same as the last two.

The setting belongs to the session. It survives a plugin reload and `/resume`. A conversation started with `/clear` begins with calls off. If you've turned on automatic chats in the iPhone app's settings, new conversations turn calls on by themselves.

While calls are off, the plugin only adds the `/callme` command and, when a new conversation begins, asks the service whether calls should turn on by themselves.

### Language

The plugin speaks the language of your phone, English or Turkish. When you change it there, the texts follow, and Claude is told with your next message. Until the service has answered for the first time, the language of macOS counts. To set that yourself, set `ERA_LANGUAGE` to `en` or `tr`. Your own messages can be in either language at any time.

## When does the phone ring?

- **Claude wants to ask you something.** Before it sends or publishes something, when a decision is yours, or when a design is ready to look at (the pictures land in the chat). It's told not to call about progress.
- **A permission dialog opens.** Your phone shows the whole command.
- **Claude asks a multiple-choice question** or **waits for you to approve a plan.**
- **Claude stops because it needs something from you.** If its last message has no plain question, a small model (Sonnet) reads the message and decides. This covers the cases where the desktop app says "Needs your input". Now and then it can miss one or ring for nothing.
- **A window is open that only your Mac can answer,** such as the form or sign-in of a connected service. Your phone tells you after two seconds, and you close the window on your Mac.
- **A card of the Claude app is open.** The app asks about a few things itself, such as access to a folder or to an app on your Mac, and no approval from the phone counts for them. Your phone says what is waiting. "I'll look" leaves the card open for you. "Go on without it" gives the step up, and Claude goes on with what doesn't need it. If the card offers "Always allow", choosing it once is enough.

### iOS Simulators

The Claude app has a simulator tool of its own, and it opens such a card for every simulator. So the plugin brings another one, `simulator`, that can be allowed from the phone. It taps, types, reads the screen, takes screenshots, and installs and starts apps.

- You're asked once for each simulator, whichever of the two tools Claude tries first. A yes holds until the session ends or you type `/callme off`. It also survives a plugin reload.
- After a yes on your phone Claude uses the plugin's tool. The card of the Claude app is never answered for you. If you allow it on your Mac, Claude uses the app's tool as usual.
- Without a yes (you decline, nobody answers, the call drops) the plugin's tool doesn't move that simulator, and Claude is told not to use, read or photograph it in any other way.
- If your permission mode or a rule of yours allows the tool without asking, you aren't asked. Once you've been asked about a simulator, only your yes counts for it in this conversation, also after `/callme off` and when you come back to it later.
- Gestures with two fingers, buttons other than Home and the postures of a folding device aren't possible.
- In a mode that never asks, the plugin can't see the app's card. If a call of the app's simulator tool hangs for 25 seconds (70 when it starts something), your phone says that a card is probably open. Once the tool has worked for a simulator, this doesn't happen any more: nothing about it changes then.
- The service on your Mac has to be new enough. With an older one your phone asks as before, and then tells you about the card.

The phone doesn't ring when an error or a usage limit stops the work. If the work began on your phone, the chat gets a line such as "You've reached your usage limit. It resets at 3:00 PM, and Claude will read your messages then." What you write in the meantime is kept and delivered once the limit resets. A question that was open stays open.

If Claude goes on by itself after a question, for example because a background command finished, the old question closes on your phone. If Claude still needs the answer, it asks again. The same question comes three times at most, and the third stays open until you answer it.

In modes that ask for permission, a permission dialog can follow something you've just approved in a call, so the phone rings a second time. The plugin doesn't turn your spoken approval into a permission by itself. It can't know that the command about to run is the thing you approved.

### Writing from the chat

What you write goes into the session as your own message.

- Claude's answer arrives while it's being written, one bubble per paragraph. The output of tools stays on your Mac.
- The three dots only show while an answer to you is being written. The rest of the time a short line says what's going on, such as "Right now: Running the tests". Commands, file paths and addresses don't appear in that line.
- The chat also lists the steps Claude has taken. A step can name a file, a website, what was searched for, or Claude's own description of a command.
- Answers go to wherever you last wrote. They start coming to your phone when you write or answer a question there, and stop when you type something on your Mac. If work that began on your phone is still running when you type on your Mac, its answer still goes to the phone.
- Work that began on your phone always ends with something in the chat: an answer, a question, or a line such as "Stopped on your Mac."
- If exactly one call, permission or question is waiting, your message is the answer to it. Writing back to a permission request doesn't approve it. It reaches Claude as an instruction. If Claude stopped with a question, what you write answers that question.
- If several calls are waiting, nobody can tell which one you mean. None is approved, and Claude asks again.
- If Claude is working, it reads your message at the next step. The message is marked as approving nothing that was asked after you wrote it. Blue ticks mean that Claude has really read it.
- If you want it read right away, Claude doesn't wait for the step to finish. A running command goes on in the background.
- If you stopped Claude on your Mac, your message waits until you type something there. A message older than an hour says when you wrote it.
- Pictures you send are saved in `~/.era/inbox` on your Mac. While calls are on, Claude looks at them without asking for permission.
- Voice messages arrive as text.
- You can choose the model, the effort and Ultracode from the chat. The change applies to that session only.
- Most slash commands work from the chat too. Commands that would close or change the conversation, such as `/clear` and `/resume`, only work on your Mac.

### Files from Claude

While calls are on, every file that Claude hands you in the session (`SendUserFile`) also lands in the chat. Sound and video play in the app, pictures show up right there, and files such as PDFs open with a tap. The phone doesn't ring for them.

- Where that tool doesn't exist, as in the terminal, Claude uses the plugin's own `send_files` tool. It opens no permission dialog, because the files only go to the phone you've paired.
- A long video can take more than a minute to prepare. Claude keeps working in the meantime.
- If a file can't be sent, because it's too large or may hold secrets, one line tells you: in the chat if you're on your phone, otherwise in the session.

### In a call

- What Claude builds in an iOS Simulator can be seen live on your phone, and so can a page or browser game that your Mac serves itself, such as `http://localhost:5173`. Claude names the simulator or the page with `show_live`, and the plugin notes the simulator, dev server or local page that your session opens by itself. Simulators of other sessions are never shown.
- A Mac app that Claude builds can be shown too: only its own window, and only to look at. Apps that are installed on the Mac are refused. macOS has to be told once that `era` may see windows (Privacy & Security, Screen Recording).
- A page is opened in a Google Chrome of its own, without a window and with an empty profile. Your own Chrome, your sign-ins and your tabs are not used. Only pages that your Mac serves itself can be shown this way.
- Saying "yes" to what was read out approves it. Claude is told exactly what was read out and approved, and not to ask about it again.
- If two risky actions are read out and you approve only one ("yes to deleting it"), only that one is approved. Claude is also told what you didn't approve. If a permission can't be split, you're asked once more about the rest.
- You can call a session yourself and give it work. What you say arrives as a message that begins with "[Said on the phone]". It never counts as the answer to a waiting permission or question.

## When you're at your Mac

You can answer a permission dialog right there, and the question on your phone closes. While a call is waiting:

- **In the terminal,** just type, or press Esc.
- **In the desktop app,** stop Claude first, then type. A message you type without stopping is queued and isn't read until the call is over.

In the terminal, a subagent's permission dialog doesn't open until its question on your phone is closed. To answer it at your Mac, type `/callme here` or send Claude any message.

## Security and privacy

- The plugin approves nothing by itself. The one exception is reading the pictures you've sent from your phone (`~/.era/inbox/<id>.jpg`). Your yes to a simulator counts for everything done in that one simulator until the session ends. A call that nobody answers, that you decline or that drops is not an approval, and Claude is told so.
- That Claude calls before it sends something depends on Claude following a rule. It isn't a technical barrier. If you need one in `bypassPermissions` mode, use Claude Code's permission rules.
- While calls are on, your phone gets what it has to show: Claude's questions and answers, the commands and changes that need your permission, the files Claude hands you, a short line about the current activity, and the list of steps. The plugin gives all of it to the `era` command on your Mac and opens no connection of its own. The service encrypts it end to end between your Mac and your phone.
- To decide whether Claude is waiting for you, the plugin may send Claude's last message and the last thing you wrote to Anthropic once more, through the account your session uses. This counts toward your usage.
- If the service isn't running, the plugin says so once, and Claude Code works as usual.

## Development

```sh
claude plugin validate .                        # manifest and hooks
claude plugin test .                            # unit tests
python3 test/e2e/e2e.py /tmp/callme             # real Claude Code, fake model, fake era (needs python3 and node)
python3 test/model/run.py /tmp/callme form      # real model; counts toward your usage
```

End-to-end tests that begin with `desktop_` run Claude Code without a terminal, the way the desktop app does. Those with `engine_` in the name don't test the plugin. They test how Claude Code takes a message from outside while it works (`test/e2e/probe`). To test another version of Claude Code, set `E2E_CLAUDE` to the path of the program. `E2E_JOBS` is the number of sessions open at the same time (4).

`SendUserFile` only exists in sessions that are signed in to an account, so `test/e2e/hands-over` stands in for it.

Don't change the plugin's files while the end-to-end tests run: the open sessions would reload it.

`test/fake-era` is a script that stands in for the service. It reads its answers from `script.json` in the folder `FAKE_ERA_DIR` and writes every call to `log.jsonl`. `test/e2e/bin/xcrun` stands in for the list of simulators, so the tests never touch a real one.

Every text for people is written as `tx('English', 'Turkish')`, with both side by side. The unit tests speak Turkish unless a test is wrapped in `inEnglish` (`test/speaking.ts`).

| File | What's in it |
|---|---|
| `hooks/register.ts` | The hooks and the flow |
| `hooks/session.ts` | What happens outside the hooks for as long as the session lasts |
| `hooks/era.ts` | Talks to the `era` command |
| `hooks/language.ts` | English or Turkish |
| `hooks/prompts.ts` | Hands the words from the phone to the session, in order and once each |
| `hooks/activity.ts` | What the session is doing, and the line about it on the phone |
| `hooks/live.ts` | Follows that step by step: when the three dots start and stop |
| `hooks/reporter.ts` | Reports the latest state until the service has it |
| `hooks/endings.ts` | The lines at the end of the work, and the time a limit resets |
| `hooks/bubbles.ts` | Splits what Claude writes into chat bubbles |
| `hooks/cards.ts` | Cards that only the Mac can answer, and what the phone is asked about them |
| `hooks/simulator.ts` | Which simulator a call means, what you have allowed, and the way to the service |
| `hooks/commands.ts` | Slash commands from the phone |
| `hooks/tuning.ts` | Model, effort and Ultracode from the phone |
| `hooks/requests.ts` | The request that goes to the phone and the decision that comes back |
| `hooks/words.ts` | Every text that Claude reads |
