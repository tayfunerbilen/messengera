# Contributing

Thank you for wanting to help. Bug reports and ideas are as welcome as code. You can write in English or Turkish.

For anything larger than a small fix, please open an issue first, so that nobody works for nothing. Security problems are reported privately: see [SECURITY.md](SECURITY.md).

## The parts

| Folder | Language | Good to know |
|---|---|---|
| `core/` | Swift 6 | `EraCore`: types, encryption and the relay client, shared with the iPhone app. `EraVoice`: what is said and understood in a call, and how risky an action is. `EraSim`: the screen of a simulator, in Objective-C. `EraService`: the service on the Mac. `era`: the command. |
| `ios/` | Swift, SwiftUI | The Xcode project is made by XcodeGen from `project.yml`. Do not edit or commit it. |
| `plugin/` | TypeScript | Hooks for Claude Code |
| `relay/` | TypeScript, Bun | No packages |

[docs/PROTOCOL.md](docs/PROTOCOL.md) is the contract between them, and `core/Sources/EraCore` is the source of truth for every type in it. If you change a message, change the type first and then the document. New fields are always optional, because older and newer versions have to work together.

[docs/DESIGN.md](docs/DESIGN.md) says how the app looks and behaves. When in doubt, do what WhatsApp, Telegram, Messages or Phone do.

## Build and test

### core

```sh
cd core
swift build --build-tests
ERA_LANGUAGE=tr swift test
```

`ERA_LANGUAGE=tr` matters: most tests compare with the Turkish texts. Without it the result depends on the language of your Mac.

Some tests need `bun` (they start the relay from this repository) or `ffmpeg` and are skipped without them. Tests that ask a real model or need a voice run only when their own variable is set; each says so in its `.enabled(if:)`.

There is no automatic run of these tests on GitHub yet, because they need a Mac. Please run them yourself. If somebody wants to add a job later, this is the core of it:

```yaml
# core:
#   runs-on: macos-latest      # needs an Xcode with Swift 6
#   defaults: { run: { working-directory: core } }
#   steps:
#     - uses: actions/checkout@<commit>
#     - uses: oven-sh/setup-bun@<commit>
#     - run: brew install ffmpeg
#     - run: ERA_LANGUAGE=tr swift test
```

To try the service without touching your own installation, give it another folder:

```sh
export ERA_HOME=/tmp/era-try
.build/debug/era setup
.build/debug/era daemon
```

`era dev-phone --home <folder>` is a phone without a phone. It pairs, receives calls and answers them from the terminal. `era dev-phone --help` lists its commands.

### ios

```sh
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig    # once; set your own values
cd ios
xcodegen
xcodebuild test -scheme EraMessenger -destination 'platform=iOS Simulator,name=<simulator>'
```

Run `xcodegen` again when files were added or removed.

Start a debug build with the argument `-demo <screen>` and the app shows sample data without a Mac. This is useful for screenshots. The names of the screens are in `ios/EraMessenger/App/Demo.swift` and the files beside it.

The simulator cannot ring on a locked screen, receive real pushes or use Face ID for real. If your change touches one of these, try it on an iPhone, or say in the pull request that you could not.

### plugin

```sh
cd plugin
claude plugin validate .
claude plugin test .
python3 test/e2e/e2e.py /tmp/callme        # needs python3 and node
```

The last one runs the real Claude Code with a made-up model and a made-up service, so it costs nothing. It takes a while; add the names of single cases to run only those.

To check the types, Claude Code first has to write its type files into `plugin/.claude-plugin/types`. It does that when an interactive session loads the plugin from the folder:

```sh
claude --plugin-dir "$PWD"                 # start it once and leave it again
npx -y -p typescript@5 tsc --noEmit -p .
```

`python3 test/model/run.py /tmp/callme form` asks a real model and uses your Claude plan.

### relay

```sh
cd relay
bun test
```

## Texts

Everything that people read or hear exists in English and Turkish. Both are written side by side, so that nobody changes one and forgets the other.

- **On the Mac** (`core/`): `tx("Okay.", tr: "Tamam.")`
- **On the phone** (`ios/`): string catalogs.
- **In the plugin**: the helper `tx(english, turkish)` in `plugin/hooks/language.ts`.

Do not keep such a text in a constant. It would stay in the language of the moment in which it was made.

If you do not speak one of the two languages, write the one you know and say so in the pull request. Somebody will help with the other.

Texts are short and plain, as one person would write to another. The words that the app does not use are in [docs/DESIGN.md](docs/DESIGN.md#rules).

Logs, comments and names in the code are English only. A comment may quote a Turkish phrase where the rule is about Turkish, as in `EraVoice`. Logs never hold message text, commands, tokens or keys.

### Adding a language

This is more than translating texts, because Messengera has to understand a spoken "yes" and recognise dangerous words. These are the places:

1. `core/Sources/EraCore/Language.swift`: the language itself. `tx` holds two texts today and has to learn a third.
2. `core/Sources/EraVoice`: yes and no, the words for risky actions, and what is said in a call. This part decides what counts as an approval, so it needs tests.
3. The string catalogs in `ios/`.
4. The texts of the plugin in `plugin/hooks`.
5. A voice.

Please open an issue before you begin.

## What counts as an approval

`EraVoice` decides whether somebody has said yes to something dangerous. Changes there need tests in both languages, also for what must **not** count: a yes with a condition, a yes to something else, a sentence that broke off. If something is unclear, the answer is no approval.

## Code style

Write code that looks like the code around it. There is no formatter to run.

- Short files and functions, and as little code as the job needs. No new packages without a good reason.
- Names say what a thing is. A comment says why, or what is not obvious.
- Tests are named after what they check, and they test behaviour.

## Pull requests

- One topic for each pull request.
- The message of a commit says in one sentence what is different now.
- GitHub runs the tests of the relay and the plugin. The others are yours.
- Leave out keys, addresses, team ids and names of real people, also in tests and pictures.

By sending a pull request you agree that your work is published under the [MIT License](LICENSE).
