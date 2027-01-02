<img src="docs/images/hero.png" alt="Messengera: your iPhone rings when Claude Code needs you">

# Messengera

[![License: MIT](https://img.shields.io/badge/license-MIT-0866FF)](LICENSE) ![iOS 17 or newer](https://img.shields.io/badge/iOS-17%2B-0866FF) ![macOS 14 or newer on Apple Silicon](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-0866FF) ![Swift 6](https://img.shields.io/badge/Swift-6-0866FF) ![English and Turkish](https://img.shields.io/badge/languages-English%20%7C%20T%C3%BCrk%C3%A7e-0866FF)

**Your iPhone rings when Claude Code needs you.**

English | [Türkçe](README.tr.md)

You start a long task in Claude Code and walk away. When Claude has to ask you something, your phone rings, and the caller is the session. Claude says where it stands and what it needs. You answer by voice or with a tap, and the session goes on from there.

During the call you can watch the app or page that Claude is building, live on your phone, and change it by talking: "make this button blue".

Between calls, every session is a chat. You can read what Claude writes, look at the pictures it sends, write back, or start a new session.

| <img src="docs/images/chats.png" width="220" alt="The list of chats, one for each session"> | <img src="docs/images/call.png" width="220" alt="A call from a session"> | <img src="docs/images/live.png" width="220" alt="A call that shows the app Claude is building, live"> |
|:---:|:---:|:---:|
| Every session is a chat | Talk it through | Watch it live |
| <img src="docs/images/chat.png" width="220" alt="Claude shows three drafts and asks which one to use"> | <img src="docs/images/question.png" width="220" alt="Claude asks before it deletes a table"> | <img src="docs/images/new-chat.png" width="220" alt="Starting a new chat with a project, a model and permissions"> |
| Look and choose | Approve with Face ID | Start a new session |

## What it does

- **Calls you** when a decision is yours, before Claude sends, publishes or deletes something, when a permission or a plan is waiting, and when Claude has stopped with a question.
- **Listens to a normal answer.** Say yes or no, ask something back, or give a new instruction ("make it blue first"). Claude can look things up in the project during the call.
- **Lets you call Claude.** Tap the phone button in a chat and say what you want.
- **Shows you the result live.** Say "show me the screen" in a call and see the iOS Simulator, web page, browser game or Mac app that the session is building, while you go on talking.
- **Moves and changes it by voice.** Say "go to the settings" and the shown screen moves. Say "add a search field here" and Claude starts on it, and the new version appears in the same picture. Meanwhile you hear and see that your words arrived and what Claude is doing. Buttons that delete, pay, send, publish or sign in wait for your yes.
- **Lets Claude use a simulator with one yes from your phone.** Other cards of the Claude app can only be answered at the Mac. For those your phone rings, and you can tell Claude to go on without them.
- **Shows each session as a chat**, with text, photos, videos, files and voice messages. You also see what Claude is doing right now, the git changes of the project, and how much of your Claude plan is used.
- **Shows the files of the project** as a folder tree: code in colours, Markdown to be read, pictures and PDFs. Files that hold passwords or keys stay on the Mac.
- **Asks for more when more is at stake.** A design comment takes one tap. Deleting data takes Face ID on the screen, or a clear "yes" in a call after you have heard what will happen.
- **Starts new sessions from the phone** in your projects or in a new folder, with the model, effort and permissions you choose.
- **Speaks English and Turkish**, in the manner you choose: friendly, chatty, short and clear, or formal.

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

The live picture goes the same way as your voice, encrypted, but over a connection of its own. The relay does not store it.

## Quick start

You run all three parts yourself: a service on your Mac, a small relay on your server, and an iPhone app that you build with Xcode. There is no Messengera account and no server of ours.

You need a Mac with Apple Silicon, Xcode 27.1 or newer, [Homebrew](https://brew.sh), [Claude Code](https://claude.com/claude-code), an iPhone with iOS 17 or newer, a **paid Apple Developer account** for push notifications, and a server with an HTTPS address.

[docs/SETUP.md](docs/SETUP.md) takes you through every step, with a check after each one. In short:

```sh
git clone https://github.com/tayfunerbilen/messengera.git
cd messengera
brew install xcodegen whisper-cpp
```

1. **Relay:** run the `relay/` folder on your server ([relay/README.md](relay/README.md)).
2. **Mac:** build the service, answer its questions, and start it.

   ```sh
   cd core
   swift build -c release
   .build/release/era setup
   .build/release/era install
   mkdir -p ~/.local/bin && ln -sf ~/.era/bin/era ~/.local/bin/era
   ```

3. **iPhone:** copy `ios/Config/Local.xcconfig.example` to `ios/Config/Local.xcconfig` and fill in your two values. Run `xcodegen` in `ios/`, open `Messengera.xcodeproj` and press Cmd+R.
4. **Pair:** run `era pair` and scan the code with the app. `era test-call` makes your phone ring.
5. **Plugin:**

   ```sh
   claude plugin marketplace add tayfunerbilen/messengera
   claude plugin install callme@messengera
   ```

Then type `/callme on` in a Claude Code session. If something does not work, `era doctor` says what is missing and how to fix it.

The phone speaks with a voice of iOS. For a more natural one that runs on your Mac: `era voice install`.

## Limits you should know

- **Calling you is a rule for Claude, not a lock.** Claude can skip it and act without asking. For things that must never happen without your approval, also use the permission rules of Claude Code (`ask` or `deny`).
- **A new chat from the phone begins with "Never ask".** Claude then runs commands and deletes files without asking. You can choose another setting before you start the chat, and the app remembers it.
- **The risk level comes from words and commands.** Messengera cannot see what a script does that it does not know. Look at the details before you approve.
- **Nobody checks that the voice is yours.** Whoever answers the call and says "yes" has approved.
- **The phone can ring twice for one thing.** In modes other than `bypassPermissions`, Claude Code may still open a permission window after you have approved in a call.
- **Cards of the Claude desktop app stay on the Mac.** The app asks about some things itself, such as access to a folder, and no answer from the phone counts for them. The phone tells you what is waiting. Only for iOS Simulators does Messengera have a tool of its own that you can allow from the phone.
- **Live pictures show what is being built, not your whole screen.** Pages need Google Chrome on the Mac and open without your sign-ins. Of a Mac app you see only its own window, and only if it is built on this Mac; installed apps cannot be shown. macOS asks for this once: allow "era" under Privacy & Security, Screen Recording. In the same network as your Mac the picture comes straight from it. Elsewhere a minute can use up to 34 MB of mobile data.
- **Your Mac has to be awake.** The service keeps it from falling asleep while a session is reachable and the Mac is plugged in. On battery it does so only while something is waiting for you or Claude is working on a message from your phone.
- **One phone per Mac** at a time.
- **Calls use your Claude plan.** Each answer is interpreted by Claude Code with your account, and while calls are on it keeps a short summary of each long session up to date for them.
- **The app is not in the App Store.** You sign it yourself, and you have to build it again when its profile expires, usually after a year.

## Privacy and security

Messages and files between your Mac and your phone are end to end encrypted (ChaCha20-Poly1305). The key is made on your Mac and reaches the phone only in the QR code that you scan. A tap that approves something is signed with a key in the Secure Enclave of the phone, and a dangerous one needs Face ID or Touch ID.

What leaves your Mac:

| Goes to | What | Can they read it? |
|---|---|---|
| Your relay | Messages, files, voice and live pictures, encrypted | No. It sees when, how much, from which address, and which side is online. |
| Apple's push service | The caller and the text of notifications, encrypted | No. Apple sees the push token, the time, an id and the words "New message". |
| Anthropic | The text of your answer, the question it belongs to, a summary of the session and the last messages, so that Claude can interpret it. While calls are on, also what was said and done in the session, to write that summary. When you ask something in a call, also the parts of the project that Claude looks up. When you move or change the shown screen by voice, also what stands on it, and for a change a picture of it. | Yes, as with everything you do in Claude Code. |
| Hugging Face and the Python package index | Only downloads of the models and voices | There is nothing of yours in them. |

Your voice is turned into text on your Mac and is not sent to Anthropic. There is no telemetry.

`~/.era` on your Mac holds the settings, keys, the last 400 messages, pictures from your phone (for 30 days) and a short summary of each long session, which Claude writes so that it knows the history in a call. Only your user account can read it. The log holds no message text, passwords or keys.

Lost your phone? Run `era unpair` on the Mac. The phone loses its access at once. What Messengera does not protect you from, and how to report a security problem: [SECURITY.md](SECURITY.md).

## Documentation

| | |
|---|---|
| [docs/SETUP.md](docs/SETUP.md) | Installation step by step, update, troubleshooting, uninstall |
| [docs/USAGE.md](docs/USAGE.md) | Calls, live pictures, approvals, chats, all commands, voices, languages |
| [plugin/README.md](plugin/README.md) | When exactly the phone rings, and what the Claude Code plugin does |
| [relay/README.md](relay/README.md) | Running the relay |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | How the parts talk to each other |
| [docs/DESIGN.md](docs/DESIGN.md) | How the app looks and behaves |

The code is in four folders: `core/` (Swift: the service and the `era` command), `ios/` (SwiftUI, CallKit), `plugin/` (TypeScript) and `relay/` (Bun, SQLite). The product is called Messengera. The command (`era`), its folder (`~/.era`) and some names in the code are older than that name and have stayed.

## Contributing

Bug reports, ideas and pull requests are welcome, in English or Turkish. [CONTRIBUTING.md](CONTRIBUTING.md) says how to build and test each part. Please also read the [code of conduct](CODE_OF_CONDUCT.md).

## License and credits

[MIT](LICENSE). The licences of code and tools by others are in [THIRD_PARTY.md](THIRD_PARTY.md).

Made by [Tayfun Erbilen](https://github.com/tayfunerbilen).

- The sound engine of the app follows [CallMeClaude](https://github.com/wutlu/callmeclaude).
- Speech recognition: [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and OpenAI's Whisper.
- Voices: [Phonon](https://huggingface.co/gradium/phonon-31m-en) by Gradium, [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) by hexgrad, and [yazgı-tts-1](https://huggingface.co/erkamk/yazgi-tts-1) by Erkam Kavak.

Messengera is an independent project. It is not made or endorsed by Anthropic or Apple.
