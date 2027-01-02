# Using Messengera

[Calls](#calls) · [Risk and approval](#risk-and-approval) · [Chats](#chats) · [Scripts](#from-your-own-scripts) · [Commands](#commands) · [Voices](#voices) · [Languages](#languages)

Type `/callme on` in a session, at any point. `/callme off` switches calls off. The setting belongs to that session. If you want every new session on the Mac to come to the phone by itself, switch on "Add new chats automatically" in the settings of the app.

## Calls

**If you are at the Mac,** answer there. Messengera waits 5 seconds before it rings for a question from Claude, and 15 seconds for permissions, plans and everything else. If you answer in that time, the phone does not ring.

**In a call,** say your answer, ask something, or give a new instruction. Claude knows what you decided and did in the session, and can look things up in the project while you wait. What you say besides the decision ("and run the tests too") also goes to the session, even if you hang up. If the session cannot be reached for 7 days, the chat tells you.

**If you do not answer or hang up,** nothing is approved, and the question waits in the chat. The phone rings again after 2 and after 10 minutes. If you decline a call, that session does not ring for 30 minutes. Questions close after 24 hours.

**You can call too.** Tap the phone button in the chat, or the camera button beside it to see at once what the session is building. If a question is waiting, it comes first. Then you say what you want.

**In a noisy place** the phone goes by the voice that is close to it. It learns in the call how loud you are, and takes a television, traffic or people farther away for none of your words. Somebody who talks right beside you as loudly as you do cannot be told apart. iOS can filter your voice as well: during a call, open Control Center and choose Voice Isolation as the microphone mode.

<img src="images/live.png" width="240" align="right" alt="A call that shows the app Claude is building, live">

**See it live.** While Claude builds an app in an iOS Simulator, or a page or browser game that your Mac serves itself (such as `http://localhost:5173`), say "show me the screen" in a call, and the picture comes to your phone while you go on talking. The button on the call screen does the same. "Turn off the picture" ends it, and so does the end of the call. When Claude calls because you should look at something, the picture comes by itself as soon as you answer. While you look, nobody asks whether there is anything else; the call ends by itself only after 10 minutes of silence. Looking approves nothing: a question that was open stays open. If it cannot be shown, you hear why.

Pages need Google Chrome on the Mac. They open in a browser of their own, without your profile, tabs and sign-ins. Nothing else on your Mac is ever shown.

**Step in by voice.** While you look, say what you want to happen on the shared screen.
- *Move it:* "Go to the settings", "scroll down", "go back", "type Ada as the name". It happens at once, without asking. Speak in the middle of it ("stop") and it stops. Buttons that delete, pay, send, publish or sign in are read out to you first and pressed only after your yes.
- *Change it:* "Make this button blue", "add a search field here", "fix this error". Claude gets your words at once, with a picture of the screen, and starts while you go on talking. A line above the buttons says that your words arrived and what Claude does right now, and now and then you hear it too; ask "what are you doing?" whenever you like. The new version comes to the same picture, and you hear in a sentence or two when it is done, when it failed, or when Claude has a question.
- *Both:* "Go to the settings and make the title there bigger."

If Claude is waiting for your answer, the change you ask for becomes that answer. A permission or a plan needs your decision first. What was done on the screen stands in the chat, one line each time.

**One question interrupts you once.** If the phone is going to ring, the notification arrives silently. If you do not answer, the same notification becomes a missed call, with a sound. A muted chat makes no sound at all. Right after a call, a question about what you just talked about only waits in the chat.

**Archive a chat** by swiping it to the left: it leaves the list, and nothing in it is lost. All of them stand behind "Archived" at the top of the list. Questions from there still reach you; mute the chat if you don't want that.

**When Claude stops because of an error or a usage limit,** the phone does not ring. The chat gets one line that says so, and what you write waits until Claude can go on.

## Risk and approval

| Risk | Examples | In a call | On the screen |
|---|---|---|---|
| Low | a comment on a design, choosing an option | one clear answer | a button |
| Medium | sending a form, a commit | a clear answer, or "yes" when it is read back to you | a button |
| High | deleting, paying, deploying, force push, a message to a customer | a clear "yes" after you have heard what will happen. If the question did not say it, it is read out to you once ("I'll delete the old table. Do you approve?") | a button and Face ID |

"No" counts at once at every level. If two dangerous steps are read out and you approve only one ("I approve the deletion"), only that one is done.

**iOS Simulators.** When Claude wants to use a simulator, you are asked once. Your yes holds for this simulator until the chat ends or you type `/callme off`. If you say no or do not answer, Claude is told to leave that simulator alone and not to look at it in another way.

**Cards of the Claude desktop app.** For a few things, such as access to a folder, the app opens a card of its own on the Mac, and no answer from the phone counts for it. Your phone rings and says what is waiting. "I'll look" leaves the card open for you. With "Go on without it" Claude gives up that step and does the rest.

**Writing is not approving.** If a permission is waiting and you write instead of tapping, Claude takes your words as an instruction. If Claude has stopped with a question, your message is the answer to it.

## Chats

<img src="images/new-chat.png" width="240" align="right" alt="Starting a new chat with a project, a model and permissions">

**What you write** reaches the session as your message. If Claude is working, it reads it at its next step. Two blue ticks mean that Claude has read it.

**What runs in the background** stands below the last message for as long as it goes on: a build, a film that is being made, helpers. You see what it is and how long it has been running, and a tap shows its latest output, or what a helper has done so far.

**Photos, videos and voice messages** work as well. A video is shrunk to 14 MB (15 minutes at most), and Claude sees it as a series of frames. Files that Claude sends open in the chat.

**A new chat from the phone:** tap "+", choose a project, and write or say the first message. You see the folders in which you have already used Claude Code, and you can make a new one. If you have several Claude accounts open, you also choose one.

The session runs in the background on your Mac, and you can open it later in the Claude app. macOS may ask for a permission on the Mac the first time, and the phone tells you when it does.

**A new chat begins with "Never ask":** Claude then runs commands and deletes files without asking. You can choose another setting before you start, and the app remembers it.

## Widgets

Hold an empty place on the home screen of the iPhone, tap Edit, then Add Widget, and look for Messengera. The small widget shows how much of your Claude limit is left, the medium one also the chats that wait for you or are at work. On the lock screen there is a ring for the limit and a line with the number of chats. Open Messengera once after you have added a widget, so that your Mac knows of it.

To choose between the limit of five hours and the weekly one, or another Claude account, hold the widget and tap Edit Widget. When the app is closed iOS brings widgets up to date only now and then, so a chat that has just finished may still look busy for some minutes.

## While Claude works for long

When a chat has been at work for three minutes and Messengera is not open, a card comes to the lock screen and into the Dynamic Island: which chat it is, how much goes on and for how long. It shows when Claude waits for you, a tap opens the chat, and it goes by itself when the work is over. iOS asks once whether you want such cards. If you wipe one away, the same work gets no other one; to have none at all, turn off Live Activities for Messengera in the Settings of the iPhone. It needs iOS 17.2 and the key for notifications from Apple.

<img src="images/live-activity.png" width="420" alt="The card in the Dynamic Island and on the lock screen, at work and waiting for an answer">

## From your own scripts

```sh
era call "Shall I deploy?" --summary "The tests have passed." && ./deploy.sh
era message "The backup is done" --file report.pdf
```

`era call` ends with 0 only when you approve or answer. For a yes or no question the chain above is safe. If you offer options with `--option`, look at which one was chosen. Do not chain it with `--wait 0`, which does not wait for an answer.

The exit codes: 0 approved or answered, 2 no, 4 no answer, 5 a new instruction instead of an approval, 3 the service is not running, 1 an error.

## Commands

In a Claude Code session:

| Command | What it does |
|---|---|
| `/callme on` | Switches calls on for this session |
| `/callme off` | Switches them off and takes back calls that are waiting |
| `/callme status` | Shows whether calls are on, the service runs and a phone is paired |
| `/callme here` | In the terminal: lets you answer the permission of a subagent here instead of on the phone |

In the terminal:

| Command | What it does |
|---|---|
| `era setup` | Sets the relay, the push key and the speech model. `era setup --help` lists the options for scripts. |
| `era install` | Installs the service or updates it, and starts it |
| `era uninstall` | Removes the service. Settings and pairing stay. |
| `era pair` | Shows a QR code for a phone. A phone that was paired before loses its access. |
| `era unpair` | Ends the access of the phone and deletes the chats on the Mac |
| `era status` | Shows the service, the phone, the chats and the open questions |
| `era doctor` | Checks the whole installation and says how to fix what is wrong |
| `era logs` | Shows the log. `-f` follows it, `-n 200` sets the number of lines. |
| `era call "question"` | Calls you and waits for the answer (30 minutes, or `--wait` seconds) |
| `era message "text"` | Sends a message, with up to 10 files (`--file`) |
| `era test-call` | Calls you with a simple question |
| `era voice install`, `list`, `status`, `remove` | Natural voices, see below |
| `era daemon` | Runs the service in this window |

Every command has help: `era call --help`.

## Voices

The phone can always speak with the voices of iOS. For more natural ones, the Mac can make the voice:

```sh
era voice list         # what there is
era voice install      # downloads and installs, needs uv
```

Then choose one in the app: Settings > Voice. The models run on your Mac, and the text of your calls is not sent to a voice service.

- **English:** Phonon, eight voices, 90 MB to download. It starts to speak at once. For four more voices: `era voice install kokoro`, 160 MB.
- **Turkish:** yazgı-tts-1, eight voices, 1.3 GB.

There is also an optional second speech recogniser for Turkish. It catches some answers that Whisper mishears. [core/Tools/ear/build.sh](../core/Tools/ear/build.sh) builds it, and the first lines of that file say how.

## Languages

<img src="images/settings.png" width="240" align="right" alt="The settings of the app">

Messengera speaks English and Turkish. The app follows the language of your iPhone, and the Mac follows the phone: calls, notifications and messages come in the same language. To use another language only for Messengera, choose it in the app under Settings > Language.

Under Settings > Conversation you say what you want to be called and how Claude talks in calls: friendly, chatty, short and clear, or formal. Without a name it uses the first name of your account on the Mac.

Until a phone is paired, the Mac uses the language of macOS. `ERA_LANGUAGE=en` or `ERA_LANGUAGE=tr` before a command changes that.

Another language is welcome: see [CONTRIBUTING.md](../CONTRIBUTING.md#adding-a-language).
