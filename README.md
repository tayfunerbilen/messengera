# Messengera

Your iPhone rings when Claude Code needs you.

English | [Türkçe](README.tr.md)

| <img src="docs/images/chats.png" width="200" alt="The list of chats"> | <img src="docs/images/call.png" width="200" alt="A call from a Claude session"> | <img src="docs/images/chat.png" width="200" alt="A chat with a Claude session"> | <img src="docs/images/new-chat.png" width="200" alt="Starting a new chat"> |
|---|---|---|---|

You start a long task in Claude Code and walk away. When Claude has to ask you something, your phone rings, and the caller is the session. Claude says where it stands and what it needs. You answer by voice or with a tap, and the session goes on from there.

Between calls, every session is a chat on your phone. You can read what Claude writes, look at the pictures it sends, write back, or start a new session.

Messengera has three parts that you run yourself: a service on your Mac, a small relay on your server, and an iPhone app that you build with Xcode. There is no Messengera account and no server of ours.

## What it does

- **Calls you** before Claude sends, publishes or deletes something, when a decision is yours, when a design is ready to look at, when a permission, question or plan is waiting, and when Claude has stopped with a question.
- **Listens to a normal answer.** Say yes or no, ask something back, or give a new instruction ("make it blue first"). It can look up things in the project during the call.
- **Lets you call Claude.** Tap the phone button in a chat and say what you want.
- **Shows each session as a chat**, with text, photos, videos, files, voice messages, and what Claude is doing right now.
- **Asks for more when more is at stake.** A design comment takes one tap. Deleting data takes Face ID on the screen, or a clear "yes" in a call after you have heard what will happen.
- **Starts new sessions from the phone** in your projects or in a new folder, with the model, effort and permissions you choose.
- **Answers yes or no questions from the notification**, if the risk is low or medium and the notification shows all of it.
- **Speaks English and Turkish.** It follows the language of your iPhone.

## How it works

```mermaid
flowchart LR
  session["Claude Code session<br/>with the plugin<br/>(plugin/)"]
  service["Messengera service<br/>on your Mac<br/>(core/)"]
  relay["Relay<br/>on your server<br/>(relay/)"]
  phone["iPhone app<br/>(ios/)"]
  apple["Apple push service"]
  claude["Claude,<br/>with your account"]

  session <-->|"era command"| service
  service <-->|"encrypted"| relay
  relay <-->|"encrypted"| phone
  service -->|"encrypted push"| apple
  apple --> phone
  service <-->|"your answer as text"| claude
```

1. The plugin tells the service on your Mac that a session needs you.
2. The service waits a few seconds, in case you answer at the Mac. Then it rings the phone through Apple's push service.
3. You talk. The phone sends your voice to the Mac, encrypted, by way of the relay. Whisper turns it into text on the Mac, and Claude works out what you meant.
4. The service checks the answer against the risk of the action and gives it to the session.

The details are in [docs/PROTOCOL.md](docs/PROTOCOL.md), and the design of the app is in [docs/DESIGN.md](docs/DESIGN.md).

## Limits you should know

- **Calling you is a rule for Claude, not a lock.** Claude can skip it and act without asking. For things that must never happen without your approval, also use the permission rules of Claude Code (`ask` or `deny`).
- **A new chat from the phone begins with "never ask".** Claude then runs commands and deletes files without asking. You can choose another setting before you start the chat, and the app remembers it.
- **The risk level comes from words and commands.** Messengera cannot see what a script does that it does not know. Look at the details before you approve.
- **Nobody checks that the voice is yours.** Whoever answers the call and says "yes" has approved.
- **The phone can ring twice for one thing.** In modes other than `bypassPermissions`, Claude Code may still open a permission window after you have approved in a call.
- **Your Mac has to be awake.** The service keeps it from falling asleep while a session is reachable and the Mac is plugged in. On battery it does so only while something is waiting for you or Claude is working on a message from your phone.
- **One phone per Mac** at a time.
- **Calls use your Claude plan.** Each answer is interpreted by Claude Code with your account.
- **The app is not in the App Store.** You sign it yourself, and you have to build it again when its profile expires, usually after a year.
- **Automatic tests cannot replace a real call.** Ringing on a locked phone, push, CallKit and the microphone can only be tried on a real iPhone.

## Privacy and security

Messages and files between your Mac and your phone are end to end encrypted (ChaCha20-Poly1305). The key is made on your Mac and reaches the phone only in the QR code that you scan. A tap that approves something is signed with a key in the Secure Enclave of the phone, and a dangerous one needs Face ID or Touch ID.

What leaves your Mac:

| Goes to | What | Can they read it? |
|---|---|---|
| Your relay | Messages, files and voice, encrypted | No. It sees when, how much, from which address, and which side is online. |
| Apple's push service | The caller and the text of notifications, encrypted | No. Apple sees the push token, the time, an id and the words "New message". |
| Anthropic | The text of your answer, the question it belongs to and the last messages, so that Claude can interpret it. When you ask something in a call, also the parts of the project that Claude looks up. | Yes, as with everything you do in Claude Code. |
| Hugging Face and the Python package index | Only downloads of the models and voices | There is nothing of yours in them. |

Your voice is turned into text on your Mac and is not sent to Anthropic. There is no telemetry.

What stays on your Mac: `~/.era` holds the settings, keys, the last 400 messages and pictures from your phone (for 30 days). Only your user account can read it. The log holds no message text, passwords or keys.

Lost your phone? Run `era unpair` on the Mac. The phone loses its access at once.

How to report a security problem, and what Messengera does not protect you from: [SECURITY.md](SECURITY.md).

## What you need

- A Mac with Apple Silicon and Xcode 27.1 or newer.
- [Homebrew](https://brew.sh) for the tools: `brew install xcodegen whisper-cpp`
- [Claude Code](https://claude.com/claude-code), signed in (`claude auth login`).
- An iPhone with iOS 17 or newer, with Face ID or Touch ID switched on.
- A paid Apple Developer account. The app needs push notifications, and Apple does not allow those with a free account. You also need an APNs key (`.p8`), with which your Mac sends the pushes. Without the key the phone rings only while the app is open.
- A server with an HTTPS address for the relay. It is small: one process in one container, with a permanent disk.
- Disk space on the Mac: 1.6 GB for Whisper. Natural voices are optional and need more: about 110 MB for the English ones, 1.3 GB for the Turkish ones.

Optional tools:

- `brew install ffmpeg`, so that Claude can send you webm, mkv, avi and ogg files.
- `brew install uv`, for the natural voices.

## Installation

Go step by step. Each step needs the one before it, and each ends with a check.

### 1. Get the code

```sh
git clone https://github.com/tayfunerbilen/messengera.git
cd messengera
```

All commands below start in this folder.

### 2. The relay

Make a password and keep it. You need it on the server and on the Mac:

```sh
openssl rand -base64 32
```

Run the `relay/` folder on your server. [relay/README.md](relay/README.md) has examples for Docker, Caddy and nginx. Three things matter:

- `ERA_RELAY_SECRET` is your password.
- `/data` is a permanent disk.
- Only one copy runs.

**Check**, with your own address:

```sh
curl https://relay.example.com/healthz     # {"ok":true}
```

### 3. The key for push notifications

1. Open [Certificates, Identifiers & Profiles > Keys](https://developer.apple.com/account/resources/authkeys/list) in your Apple Developer account.
2. Create a key with "Apple Push Notifications service (APNs)". If you are asked for an environment, choose the one for sandbox and production.
3. Download the `.p8` file. Apple lets you download it only once.
4. Note the Key ID (it is also in the name of the file) and your Team ID.

**Check**: you have a file named like `AuthKey_ABCDE12345.p8`. Never put it into a repository.

### 4. The service on the Mac

```sh
cd core
swift build -c release
.build/release/era setup
.build/release/era install
mkdir -p ~/.local/bin && ln -sf ~/.era/bin/era ~/.local/bin/era
```

`era setup` asks for the address and the password of the relay, for the `.p8` file with its ids, and whether it may download the Whisper model (1.6 GB). `era install` copies the program to `~/.era/bin` and starts it. From then on it starts when you log in.

If `era` is not found, `~/.local/bin` is not in your `PATH`. Add it, or write `~/.era/bin/era` instead of `era`.

**Check**:

```sh
era doctor
```

Only the phone and the Claude plugin should be missing now.

### 5. The iPhone app

All identifiers are in one file. Copy the example:

```sh
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
```

Open `ios/Config/Local.xcconfig` and set two values:

```
DEVELOPMENT_TEAM = ABCDE12345
APP_ID = com.yourname.messengera
```

`DEVELOPMENT_TEAM` is your Team ID. `APP_ID` is a name of your own that nobody else uses. The app group, the keychain group, the notification extension and the push topic are made from it. Git ignores this file.

Then make the Xcode project and open it:

```sh
cd ios
xcodegen
open EraMessenger.xcodeproj
```

Connect your iPhone, choose it in Xcode and press Cmd+R. Two things can come up on the phone the first time:

- iOS asks for Developer Mode: Settings > Privacy & Security > Developer Mode.
- iOS does not trust the app: Settings > General > VPN & Device Management.

**Check**: the app opens and asks you to connect your Mac.

### 6. Pair the phone

On the Mac:

```sh
era pair
```

Scan the QR code with the app and allow what it asks for. The code is valid for 10 minutes. It holds the key to your messages, so do not share it or post a screenshot of it.

**Check**:

```sh
era test-call
```

Your phone rings, and your answer appears in the terminal. Do this once more while the phone is **locked**.

### 7. The Claude Code plugin

```sh
claude plugin marketplace add tayfunerbilen/messengera
claude plugin install callme@era-messenger
```

To use the plugin from your copy of the code instead, give the full path of the folder: `claude plugin marketplace add /full/path/to/messengera`.

**Check**: open a new Claude Code session and type `/callme on`, then `/callme status`. The session appears as a chat on your phone. `era doctor` has no errors any more.

### 8. Natural voices (optional)

Without this step the phone speaks with a voice of iOS. See [Voices](#voices).

## Use

Type `/callme on` in a session, also in the middle of it. `/callme off` switches calls off. The setting belongs to that session. If you want every new session on the Mac to come to the phone by itself, switch on "Add new chats automatically" in the settings of the app.

**One question interrupts you once.** If the phone is going to ring, the notification arrives silently. If you do not answer, the same notification becomes a missed call, with a sound. A muted chat makes no sound at all.

**If you are at the Mac,** answer there. Messengera waits 5 seconds before it rings for a question from Claude, and 15 seconds for permissions, plans and everything else. If you answer in that time, the phone does not ring.

**In a call,** say your answer, ask something, or give a new instruction. What you say besides the decision ("and run the tests too") also goes to the session, even if you hang up. If the session cannot be reached for 7 days, the chat tells you.

| Risk | Examples | In a call | On the screen |
|---|---|---|---|
| Low | a comment on a design, choosing an option | one clear answer | a button |
| Medium | sending a form, a commit | a clear answer, or "yes" when it is read back to you | a button |
| High | deleting, paying, deploying, force push, a message to a customer | a clear "yes" after you have heard what will happen. If the question did not say it, it is read out to you once ("I am deleting the old table. Do you approve?") | a button and Face ID |

"No" counts at once at every level. If two dangerous steps are read out and you approve only one ("I approve the deletion"), only that one is done.

<img src="docs/images/question.png" width="240" align="right" alt="A question with its buttons in the chat">

**If you do not answer or hang up,** nothing is approved, and the question waits in the chat. The phone rings again after 2 and after 10 minutes. If you decline a call, that session does not ring for 30 minutes. Questions close after 24 hours.

**When Claude stops because of an error or a usage limit,** the phone does not ring. The chat gets one line that says so, and what you write waits until Claude can go on.

**You can call too.** Tap the phone button in the chat. If a question is waiting, it comes first. Then you say what you want.

**What you write in the chat** reaches the session as your message. If Claude is working, it reads it at its next step. You can send photos, videos and voice messages. A video is shrunk to 14 MB (15 minutes at most), and Claude sees it as a series of frames. Two blue ticks mean that Claude has read your message.

**Writing is not approving.** If a permission is waiting and you write instead of tapping, Claude takes your words as an instruction. If Claude has stopped with a question, your message is the answer to it.

**A new chat from the phone:** tap "+", choose a project, and write or say the first message. You see the folders in which you have already used Claude Code, and you can make a new one. The session runs in the background on your Mac, and you can open it later in the Claude app. If you have several Claude accounts open, you also choose one. macOS may ask for a permission on the Mac the first time, and the phone tells you when it does.

**From your own scripts:**

```sh
era call "Shall I deploy?" --summary "The tests have passed." && ./deploy.sh
era message "The backup is done" --file report.pdf
```

`era call` ends with 0 only when you approve or answer. For a yes or no question the chain above is safe. If you offer options with `--option`, look at which one was chosen. Do not chain it with `--wait 0`, which does not wait for an answer.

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

The exit codes of `era call`: 0 approved or answered, 2 no, 4 no answer, 5 a new instruction instead of an approval, 3 the service is not running, 1 an error.

Every command has help: `era call --help`.

## Voices

The phone can always speak with the voices of iOS. For more natural ones, the Mac can make the voice:

```sh
era voice list         # what there is
era voice install      # downloads and installs, needs uv
```

Then choose one in the app: Settings > Voice. The models run on your Mac, and the text of your calls is not sent to a voice service.

- **English:** Phonon, eight voices, about 110 MB on the disk. It starts to speak at once. For four more voices: `era voice install kokoro`, about 300 MB.
- **Turkish:** yazgı-tts-1, about 1.3 GB.

There is also an optional second speech recogniser for Turkish. It catches some answers that Whisper mishears. `core/Tools/ear/build.sh` builds it, and the first lines of that file say what it needs.

## Languages

<img src="docs/images/settings.png" width="240" align="right" alt="The settings of the app">

Messengera speaks English and Turkish. The app follows the language of your iPhone, and the Mac follows the phone: calls, notifications and messages come in the same language. To use another language only for Messengera, change it in the iOS settings of the app.

Until a phone is paired, the Mac uses the language of macOS. `ERA_LANGUAGE=en` or `ERA_LANGUAGE=tr` before a command changes that.

**Adding a language** is more than translating texts, because Messengera has to understand a spoken "yes" and recognise dangerous words. These are the places:

1. `core/Sources/EraCore/Language.swift`: the language itself. `tx` holds two texts today and has to learn a third.
2. `core/Sources/EraVoice`: yes and no, the words for risky actions, and what is said in a call. This part decides what counts as an approval, so it needs tests.
3. The string catalogs in `ios/`.
4. The texts of the plugin in `plugin/hooks`.
5. A voice.

Please open an issue before you begin.

## Update

```sh
git pull
cd core && swift build -c release && .build/release/era install
claude plugin marketplace update era-messenger
claude plugin update callme@era-messenger
```

Run `xcodegen` in `ios/` and start the app from Xcode again. A call that is running ends when the service is installed. Old and new versions of the parts work together, so the order does not matter.

## Troubleshooting

Start with `era doctor`. It says what is missing and which command fixes it. For more, look at `era logs -f`.

| Problem | What to do |
|---|---|
| The phone rings only while the app is open | The push key is missing or refused. Enter it again with `era setup`, then open the app once. |
| The phone does not ring at all | Does `/callme status` say that calls are on? Does `era status` show the phone? A Focus on the phone can also silence it. |
| The relay does not answer | Check the process on your server and its HTTPS address. Messages wait and go out when the connection is back. |
| The phone says "Connect again" | Run `era pair` on the Mac, tap the button on the phone and scan the code. |
| It misunderstands you | What it heard is in the chat. Correct it there, with a button or in writing. |
| It says in a call that it cannot hear or understand you | Whisper or Claude is not working. Run `era doctor`. If your login has expired: `claude auth login`. |
| You set up Face ID again, and approvals on the screen are refused | The old key is no longer valid. Pair again with `era pair`. |
| You lost the phone | `era unpair`. |
| Xcode says that the app identifier is not available | Somebody else uses it. Choose another `APP_ID`, run `xcodegen` and build again. |
| macOS asks for the same permissions after every update | The program is signed only for this build. Create a developer certificate with your Apple account in Xcode, then run `era install`. |

## Uninstall

```sh
era unpair
era uninstall
claude plugin uninstall callme@era-messenger
claude plugin marketplace remove era-messenger
rm ~/.local/bin/era
```

Your settings, the models and the voices stay in `~/.era`. Delete that folder if you do not want to keep them. Then delete the app from the phone, and the container and its data from your server.

## Project layout

| Folder | What is in it |
|---|---|
| `core/` | The `era` command and the service on the Mac (Swift) |
| `ios/` | The iPhone app (SwiftUI, CallKit) |
| `plugin/` | The Claude Code plugin: `/callme` and the tool with which Claude calls you |
| `relay/` | The relay (Bun, SQLite) |
| `docs/` | [PROTOCOL.md](docs/PROTOCOL.md), how the parts talk to each other. [DESIGN.md](docs/DESIGN.md), how the app looks and behaves. |

The product is called Messengera. The command (`era`), its folder (`~/.era`) and the names in the code are older than that name and have stayed.

## Contributing

Bug reports, ideas and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to build and test each part. Please also read the [code of conduct](CODE_OF_CONDUCT.md).

## License

[MIT](LICENSE). The licences of code and tools by others are in [THIRD_PARTY.md](THIRD_PARTY.md).

## Credits

Made by [Tayfun Erbilen](https://github.com/tayfunerbilen).

- The sound engine of the app follows [CallMeClaude](https://github.com/wutlu/callmeclaude).
- Speech recognition: [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and OpenAI's Whisper.
- Voices: [Phonon](https://huggingface.co/gradium/phonon-31m-en) by Gradium, [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) by hexgrad, and [yazgı-tts-1](https://huggingface.co/erkamk/yazgi-tts-1) by Erkam Kavak.

Messengera is an independent project. It is not made or endorsed by Anthropic or Apple.
