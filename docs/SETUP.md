# Setup

Go step by step. Each step needs the one before it, and each ends with a check.

## What you need

- A Mac with Apple Silicon and Xcode 27.1 or newer.
- [Homebrew](https://brew.sh) for the tools: `brew install xcodegen whisper-cpp`
- [Claude Code](https://claude.com/claude-code), signed in (`claude auth login`).
- An iPhone with iOS 17 or newer, with Face ID or Touch ID switched on.
- A paid Apple Developer account. The app needs push notifications, and Apple does not allow those with a free account. You also need an APNs key (`.p8`), with which your Mac sends the pushes. Without the key the phone rings only while the app is open.
- A server with an HTTPS address for the relay. It is small: one process in one container, with a permanent disk.
- Disk space on the Mac: 1.6 GB for Whisper. Natural voices are optional and need more: 90 MB for the English ones, 1.3 GB for the Turkish ones.

Optional tools:

- `brew install ffmpeg`, so that Claude can send you webm, mkv, avi and ogg files.
- `brew install uv`, for the natural voices.
- Google Chrome, to see web pages and browser games live in a call. Simulators do not need it.

## 1. Get the code

```sh
git clone https://github.com/tayfunerbilen/messengera.git
cd messengera
```

All commands below start in this folder.

## 2. The relay

Make a password and keep it. You need it on the server and on the Mac:

```sh
openssl rand -base64 32
```

Run the `relay/` folder on your server. The shortest way is Docker Compose, which also takes care of HTTPS: [relay/README.md](../relay/README.md#with-docker-compose). The same page has examples for a proxy of your own, with Caddy or nginx. Three things matter:

- `ERA_RELAY_SECRET` is your password.
- `/data` is a permanent disk.
- Only one copy runs.

**Check**, with your own address:

```sh
curl https://relay.example.com/healthz     # {"ok":true}
```

## 3. The key for push notifications

1. Open [Certificates, Identifiers & Profiles > Keys](https://developer.apple.com/account/resources/authkeys/list) in your Apple Developer account.
2. Create a key with "Apple Push Notifications service (APNs)". If you are asked for an environment, choose the one for sandbox and production.
3. Download the `.p8` file. Apple lets you download it only once.
4. Note the Key ID (it is also in the name of the file) and your Team ID.

**Check**: you have a file named like `AuthKey_ABCDE12345.p8`. Never put it into a repository.

## 4. The service on the Mac

```sh
cd core
swift build -c release
.build/release/era setup
.build/release/era install
mkdir -p ~/.local/bin && ln -sf ~/.era/bin/era ~/.local/bin/era
```

`era setup` asks for the address and the password of the relay, for the `.p8` file with its ids, and whether it may download the Whisper model (1.6 GB). You can run it again at any time to change something. `era install` copies the program to `~/.era/bin` and starts it. From then on it starts when you log in.

If `era` is not found, `~/.local/bin` is not in your `PATH`. Add it, or write `~/.era/bin/era` instead of `era`.

**Check**:

```sh
era doctor
```

Only the phone and the Claude plugin should be missing now. Lines with `✗` have to be fixed. Lines with `!` tell you what works less well, for example that `ffmpeg` is missing.

## 5. The iPhone app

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
open Messengera.xcodeproj
```

Connect your iPhone, choose it in Xcode and press Cmd+R. Two things can come up on the phone the first time:

- iOS asks for Developer Mode: Settings > Privacy & Security > Developer Mode.
- iOS does not trust the app: Settings > General > VPN & Device Management.

**Check**: the app opens and shows "Connect your Mac".

## 6. Pair the phone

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

## 7. The Claude Code plugin

```sh
claude plugin marketplace add tayfunerbilen/messengera
claude plugin install callme@messengera
```

To use the plugin from your copy of the code instead, give the full path of the folder: `claude plugin marketplace add /full/path/to/messengera`.

**Check**: open a new Claude Code session and type `/callme on`, then `/callme status`. The session appears as a chat on your phone. `era doctor` has no errors any more.

## 8. Natural voices (optional)

Without this step the phone speaks with a voice of iOS. See [Voices](USAGE.md#voices).

## Update

```sh
git pull
cd core && swift build -c release && .build/release/era install
claude plugin marketplace update messengera
claude plugin update callme@messengera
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
claude plugin uninstall callme@messengera
claude plugin marketplace remove messengera
rm ~/.local/bin/era
```

Your settings, the models and the voices stay in `~/.era`. Delete that folder if you do not want to keep them. Then delete the app from the phone, and the container and its data from your server.
