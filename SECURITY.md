# Security

## Reporting a problem

Please do not open a public issue for a security problem. Report it privately on GitHub: open the **Security** tab of this repository and choose **Report a vulnerability**.

Say what you found, how to repeat it and what somebody could do with it. Leave out real keys, pairing codes and messages. You get an answer there, and we agree on when to publish it.

Only the newest version on the `main` branch gets fixes.

## What Messengera protects

- **Content on the way.** Messages, files, voice and the text of notifications are encrypted between the Mac and the phone (ChaCha20-Poly1305, with keys derived from one root key per pairing). The relay and Apple's push service carry them and cannot read or change them.
- **Order and repetition.** Every message has a rising number. An old message that is sent again is refused.
- **Approvals by tap.** The Mac accepts a decision only if it is signed by the paired phone, for exactly this request. Approving something dangerous needs the key that Face ID or Touch ID opens.
- **Approvals by voice.** Silence, hanging up, unclear words and lost connections are never an approval. For something dangerous, the user must have heard what will happen and then say a clear "yes".
- **Files.** Keys, certificates, `.env` files and folders with logins are not sent to the phone. Secrets that Messengera recognises are blacked out in what it shows. This works by patterns, so it can miss some.
- **Live pictures.** Only the simulator or the local page of the session you talk to is shown, never the whole screen, another app or your own browser. The pictures are encrypted like everything else, and the relay does not store them. Buttons that Messengera takes for deleting, paying, sending, publishing or signing in are pressed only after your yes. What you type into a password field by voice is kept out of the chat and the log.
- **Data on the Mac.** `~/.era` can be read only by your user account. The socket of the service is in it.

## What it does not protect

- **Somebody who can run programs as you on the Mac.** They can read `~/.era` and talk to the service.
- **Somebody who gets the pairing code.** The QR code holds the root key. Do not share it. It can be used once and only for 10 minutes, but whoever has seen it knows the key. Pair again if you are not sure.
- **Recorded traffic after a stolen key.** There is one root key per pairing and no forward secrecy. Whoever has the key and the recorded envelopes can read them. `era pair` makes a new key.
- **A stranger who answers your phone.** Nobody checks whose voice says "yes".
- **Claude itself.** Calling you before a risky action is a rule that Claude follows, not a barrier. A page or a file that Claude reads could try to talk it out of the rule. For things that must not happen, use the permission rules of Claude Code.
- **Actions that look harmless.** The risk level comes from words and commands, and for a button on the shown screen from its name and its surroundings. A script with an innocent name can do anything.
- **What others see around the content.** The relay sees when and how much is sent, the addresses of both devices and which one is online. Apple sees that a push was sent to your phone.
- **A relay that is out of order.** It can delay or drop messages. It cannot approve anything.

What goes to Anthropic is listed in the [README](README.md#privacy-and-security).

## If you lose the phone

Run `era unpair` on the Mac. The phone loses its access at once. Chats that it has already received can still be on it, protected by its passcode.

## If the relay password leaks

Whoever has it can use your relay for a pairing of their own. They cannot read yours. Change `ERA_RELAY_SECRET` on the server, restart the relay, and run `era setup` on the Mac.
