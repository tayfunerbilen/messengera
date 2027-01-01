# Messengera protocol

The product is called Messengera. The command `era`, `~/.era`, bundle ids, type names and the pairing scheme keep their first name; people never see "Era" in a text.

Contract between the four parts. `core/Sources/EraCore` is the source of truth for every type named here; change it first, then this file.

```
Claude session ─ plugin/ ──(runs `era plugin …`)── era service (core/Sources/era)
                                                      │ RelayClient, encrypted
                                                   relay/  (sees only envelopes)
                                                      │ RelayClient, encrypted
                                                   ios/   + VoIP push sent by the service straight to Apple
```

What people read and hear is English or Turkish. The phone decides which: it follows the language of iOS and tells the Mac in `hello.language` (section 2). This file quotes the English texts; in the code the Turkish ones stand beside them (`tx("English", tr: "Türkçe")` in Swift on the Mac, a helper in the plugin, string catalogs on the phone). Code, comments and logs are English.

**Old and new versions** work together: new fields are always optional, a reader ignores fields it does not know, and a missing field means what it meant before the field existed.

## 1. Relay (`relay/`)

One Bun process, SQLite plus a blob folder, no knowledge of content. Plain HTTP; TLS is the host's job.
Env: `ERA_RELAY_SECRET` (required, at least 24 characters), `PORT` (8787), `ERA_DATA_DIR` (`./data`), `ERA_TRUST_PROXY` (`1`: the client address is the last value of `X-Forwarded-For`).
Tokens and codes are random 32 bytes base64url, stored only as SHA-256, compared in constant time. Auth is always `Authorization: Bearer …`, never in a URL.

| Request | Auth | Result |
|---|---|---|
| `GET /healthz` | none | `{"ok":true}` |
| `POST /v1/rooms` | relay secret | `{"room","macToken","code"}` |
| `POST /v1/rooms/:room/code` | mac token | `{"code"}`; earlier codes stop working |
| `POST /v1/rooms/:room/claim` body `{"code"}` | none | `{"phoneToken"}`; the code is spent, the previous phone token is revoked and its sockets closed, queued envelopes for and from the old phone are dropped |
| `DELETE /v1/rooms/:room` | mac token | 204; the room, its tokens, envelopes and blobs are gone, sockets close with 4001 |
| `PUT /v1/rooms/:room/blobs/:id` | mac or phone | 204; body at most 15 MB with a `Content-Length` (otherwise 400); id is a lowercase UUID; an existing id is 409 |
| `GET`, `DELETE` same path | mac or phone | bytes / 204 |
| `GET /v1/rooms/:room/ws` | mac or phone | WebSocket; the token decides the role |
| `GET /v1/rooms/:room/live` | mac or phone | a second WebSocket, only for live pictures; a relay without it answers 404 |

Errors are `{"error":"code"}`: 400, 401, 404, 409, 413, 429, 507. A wrong or expired claim is 404. Codes live 10 minutes. Claims and failed auth are limited per IP.

WebSocket frames are JSON text.
Client: `{"t":"send","env":Envelope}`, `{"t":"ack","cursor":n}`.
Server: `{"t":"hello","peer":bool}` first, then every unacknowledged envelope in order; `{"t":"msg","cursor":n,"env":Envelope}`; `{"t":"sent","id":envId}` once stored; `{"t":"peer","online":bool}`; `{"t":"error","code":string,"id"?:envId}`.

While the other device is connected, a client has up to 8 envelopes on the way without waiting for `sent`; a round trip per message would be heard in a call. Otherwise, and until everything is out after an `error` for want of room, it sends one by one. An envelope that was refused and overtaken by a later one goes out again with a new `seq`, because the receiver takes no lower one.

Rules: `env.from` must equal the socket's role. Envelopes are stored before `sent`, delivered in arrival order to the other role, kept until acknowledged or `expiresAt` (at most 7 days). A repeated envelope id gets `sent` again and is not stored twice, also after it was delivered (remember ids for 7 days). One live socket per role; a newer one replaces the older (close code 4000). Other close codes: 4001 the token was revoked, 1001 the relay is going down. Limits: 256 KB per envelope, 2000 queued envelopes and 500 MB of blobs per room, blobs expire after 7 days. A new blob that does not fit replaces the oldest ones of its room; 507 means that it is larger than the whole room or that the disk is full.

Error codes: `bad_request`, `wrong_role`, `too_large` (that envelope will never be accepted: the client drops it), `queue_full`, `storage_full`, `internal` (the client keeps it and tries again). `id` names the envelope when it is known; without it the error is about the one that is under way.
The client sends its outbox strictly in `seq` order, also after a reconnect, and the next envelope only after `sent` or a final refusal of the one before. The receiver drops anything that is not newer than the last `seq` it accepted, so an envelope that overtakes an older one would lose the older one.
`seq` follows the clock: the larger of the last one plus 1 and the current time in milliseconds. A side that lost its state file or got an old one back is therefore still heard.
`RelayClient.send` throws `RelayError.http(413)` for a message that is too large and queues nothing. Otherwise it returns the id of the envelope; the caller may choose that id itself, so that it knows it before anything can happen to it. `RelayEvent.stored(id)` follows once the relay has the envelope, `RelayEvent.refused(id, reason)` when it will never arrive: `too_large`, `bad_request`, `wrong_role`, or `expired` when its time ran out before it could leave. Both also come after a reconnect or a new start of the program, for whatever was still waiting, and neither is kept: a program that ends in between learns the rest from the next `snapshot`. `waitUntilSent(timeoutSeconds:)` returns true once the relay has stored everything. The state file exists from `init` on, so a pairing without it means that the app's data was deleted.

**Live pictures** go over `/live` and not over `/ws`, where they would hold up the voice. The relay passes binary frames on to the other role at once, from memory: nothing is stored, repeated or logged, and what does not arrive is gone. `LiveSocket` in EraCore is the client for both sides.
- One live socket per role; a newer one replaces the older (4000). The other close codes are those of `/ws`. A live socket does not make a device count as online, and the frames of `/ws` do not mention it.
- The only text frame is `{"t":"live","peer":bool}`, from the relay. Each side gets it when it connects, and whenever the other one comes or goes; also when a newer socket of the other side takes the place of an older one. After every `peer: true` the Mac begins with a key frame.
- A frame is `flags` (1 byte; bit 0: key frame), `number` (8 bytes, big endian, rising from 1 for each side and stream, also across reconnects), then nonce (12), ciphertext and tag (16) of ChaCha20-Poly1305. The relay reads bit 0 and nothing else.
- Keys: `live = HKDF-SHA256(rootKey, salt: room, info: "era1 live")`, and from it one key per direction with `salt: stream` and the info `era1 live mac to phone` or `era1 live phone to mac`. Additional data: `era1|live|<stream>|<role of the sender>|`, then flags and number. The receiver takes only numbers above the last one.
- Inside, Mac to phone: `1`, the clock of the Mac in ms (UInt64), the number of parameter sets (UInt8), each with its length (UInt16) in front (SPS and PPS, only in a key frame), then H.264 with four length bytes in front of every unit. Phone to Mac: `2`, the highest number that arrived (UInt64), and `1` when nothing can be decoded before the next key frame, else `0`. Numbers are big endian.
- The Mac holds back by itself, by these confirmations (`LivePacer`), and leaves a picture out before it is encoded. The relay has only a safety net: with more than 256 KB unsent to the phone it leaves out pictures, and then all until a key frame that comes when less is waiting. Once the line is free it sends the Mac `peer: true` again, so that this key frame comes. Confirmations are never held back by that.
- Ignored without an answer: text, empty frames, frames over 512 KB, frames while the other side is not there, and what one socket sends beyond 2 MB in a second. If that hits a picture, the next one that passes is a key frame.
- `LiveSocket` connects again after a loss. It gives up with 401 (or 4001), with 404 if it was never connected, and with the second 4000: another socket of the same device keeps the place then.

## 2. Pairing

`era pair` prints a QR code of `PairingCode.url`. The phone scans it, calls `RelayClient.claim`, creates its two signing keys, connects and sends `hello`. The Mac pins `tapKey`, `biometricKey` and `bundleId` from the first `hello` after `era pair`, answers with `snapshot`, and prints the device name. A later `hello` with other keys is ignored with a warning. `era pair` always starts a new room and `era unpair` leaves none; both delete the old room at the relay, so old keys and tokens die.
Keys: `tapKey` is a Secure Enclave P-256 key usable after first unlock. `biometricKey` is a Secure Enclave key with `.biometryCurrentSet`; a phone without Face ID or Touch ID cannot be paired. Only the simulator may use software keys.

The phone sends `hello` on every connect and whenever a push token changes; the Mac answers with `snapshot`. A `hello` with a `voipToken` but no `alertToken` comes from an app that has just started: the Mac keeps the alert token it knows. The phone also sends its `ChatSettings` again after a `snapshot` (section 5). `syncRequest`, phone to Mac, asks for a new `snapshot`.
`hello.language` is `en` or `tr`. Everything that the Mac says and writes for this phone is in that language. Without the field, from an app that knew only Turkish, it is `tr`; a language that this version does not know counts as `en`. During an answered call the Mac keeps its language and follows afterwards. While no phone is paired the Mac follows `ERA_LANGUAGE`, else the languages of macOS: the first one that Messengera knows, and English when it knows none of them.

`hello.manner` `{name?, style}` says how the user wants to be spoken to in calls. `name`: what they are called, at most 30 characters, only letters, spaces, dots, hyphens and apostrophes; without it the Mac takes the first name of its own user. `style`: `warm` (also for one that this version does not know), `chatty`, `brief` or `formal`; formal Turkish says "siz". It counts from the next call on.
`hello.showsLive: true`: the app can play live pictures in a call (section 6). Without it the Mac starts none and sends no `callLive`.
`hello.showsWork: true`: the app knows `callWork` (section 6). `hello.showsGlance: true`: the user has a widget, which wants `glance`.
A `hello` without both tokens means that the phone removed the pairing itself: the Mac forgets both and sends no pushes.

## 3. Push (sent by the service)

VoIP: topic `<bundleId>.voip`, type `voip`, priority 10, expiration 0, payload `{"aps":{},"era":sealPush(CallRing, kind:"voip")}`.
Alert: topic `<bundleId>`, type `alert`, payload `{"aps":{"alert":{"title":"Messengera","body":"New message"},"mutable-content":1,"sound":"default","interruption-level":"active"},"era":sealPush(AlertContent, kind:"alert")}`. A notification service extension replaces the text and groups by session. Nothing readable for Apple names the session. `apns-collapse-id` is the id of the request or of the message, so a later alert for a request, and a push that was sent twice, take the place of the earlier one. Title and body are cut so that the payload stays below Apple's 4 KB.
Silent: topic `<bundleId>`, type `background`, priority 5, payload `{"aps":{"content-available":1},"era":sealPush(Glance, kind:"glance")}`, only for widgets (section 5, `glance`).

What blocks Claude is heard at once and rings when it stays open. Everything else interrupts once:

| Alert | Level | Sound |
|---|---|---|
| a permission, a question or a plan: Claude is blocked until it is answered | `time-sensitive` | yes, at once; the call follows after 15 s without an answer |
| `call_user`, or a session that stopped, when it will ring | `passive` | no: the call is the interruption |
| the ring that nobody answered, each time, same collapse id | `active` | yes |
| a question that waits and cannot ring (the phone gave no VoIP token, or the relay has been away for 30 s when it should ring) | `time-sensitive` | yes |
| a session that stopped and does not ring; any question during the 30 minutes after a declined call | `active` | yes |
| what Claude merely says, a note about the session | `active`; `passive` while more of it arrives in a row | the first words of an answer when the last sound is 60 s ago, and the end of a turn when it is 8 s ago; a note within 10 s of a sound makes none |
| "Your message couldn't be read for 7 days." | `active` | yes |
| "A permission window is open on your Mac. I'm waiting until it's answered.", once per window | `time-sensitive` | yes |
| everything in a muted chat | `passive` | no |

A declined call, one answered on the Mac and one that was talked about send no second alert.

When the Mac cannot reach Apple, the service keeps the alert in memory and sends it again as long as, or as soon as, it has the relay, at most three times. A restart of the service drops it; the message itself is kept. An alert for a request that was closed meanwhile is dropped.

**`AlertContent`** `{title, body, sessionId, requestId?, kind?, isComplete?, actionHash?, yesTitle?}`
- `kind`: `message` (Claude wrote something, or the session stopped), `question` (choices, a form, an open question), `yesno` (yes or no, `low` or `medium`, and everything it is about stands in `body`), `decide` (yes or no that has to be opened: `high`, or more to read than the notification shows), `missedCall`. Missing or unknown counts as `message`.
- `isComplete`: nothing was cut, blacked out or left out of `body`. False also when the request has attachments or details that only the chat shows.
- `actionHash` and `yesTitle` come only with `yesno`. `yesTitle` is `yesLabel`, else "Allow" for a permission and "Yes".

**Answering from a notification:** only `yesno` offers yes and no. The answer is an ordinary `decision` with this `requestId` and `actionHash`, signed with `tapKey`, and the service checks it like every tap: `low` and `medium` are accepted, `high` with `allow` is refused (`rejected`). "No" needs no Face ID at any level.

Every ring goes out both as push and as `callRing` over the relay, and only while the Mac is connected to the relay; the phone treats the same `callId` once. A ring is never cancelled by push: the phone connects to the relay as soon as it wakes and receives `callEnd`.
Without an APNs key everything works while the app is open.

## 4. Life of a request

`open → decided → applied`, or `resolvedLocally`, `expired`, `cancelled`. Only the service changes a status. It sends the full `request` again after every change.

1. The plugin or `era call` creates a request. The service sets the risk, uploads attachments, sends `request`, one agent `chat` message that refers to it, and an alert push (section 3).
2. After the grace period (default 5 s for `call`, 15 s for the others, so an answer at the Mac does not ring the phone) it rings, if the ring policy allows.
3. The first valid decision wins, from any channel. The waiting plugin gets it, then the status is `applied` and the phone gets a `receipt` for taps.

**`yesLabel`:** optional words for the yes button of a yes or no question ("Yes, send it"), given by the caller and never guessed. One line, at most 24 characters, starts with "Yes" (in Turkish "Evet") and has no negation ("Yes, don't delete") in it; anything else is dropped, not cut. The service drops it for `high` and for requests with choices or questions, and counts its words for the risk. It is not part of `actionHash`, so older phones that ignore it still compute the same hash. Without it the phone shows "Allow" for `permission`, "Start" for `plan` and "Yes" for the rest; `high` always shows "Approve with Face ID".

**`summary`** may be empty. Nobody fills it with a sentence that only announces the question ("I have a question for you."); in a call the service adds such words itself. For several questions `prompt` is their texts, one per line. The `chat` message of a request is `summary` and `prompt` with an empty line between them, or `prompt` alone.

**Not a decision:** hanging up, declining, silence, timeouts, unclear speech, lost connections. The request stays open. Words that were understood before that are not lost, see "Nothing said is lost" in section 6; hanging up turns none of them into an approval, only a clear yes is one.

**Ring policy:** one call at a time; waiting requests queue by risk, then age. Ring 35 s. Unanswered: again after 2 and 10 minutes, then chat only. A call that broke off, also because the service restarted, counts as unanswered for the request it was about; one that ended normally does not ring again, and neither does one in which the user said nothing for about 2 minutes while the phone stayed connected (muted, for example): it ends as `finished`. Declined: that session does not ring for 30 minutes unless the user writes or calls, also when the `declined` arrives after the ring was over. An incoming call that CallKit ends within about a second of being shown is reported as `failed`, not `declined`: nobody can have decided that fast. While the Mac is offline nothing rings and no attempt is used up; after connecting it waits 3 s for answers that are on their way. Requests of a session that is offline do not ring. `stopped` requests ring only when the message really asks something; they take `allow`, `deny` and `instruct`. An error or a usage limit is no request: it comes as a system message (section 5). Requests expire after 24 h.

**Risk:** decided by the service. `high`: deleting files or data, force push, `reset --hard`, publishing or deploying to production, payments, secrets or credentials, sending to third parties outside a form the user described as routine, and anything that matches the same words in `call` text (Turkish and English). The grammatical form changes nothing: "shall I remove the files", "the files will be removed" and "the removal of the files" are the same action, and so is "the files will be removed through the form". The object may stand in another sentence: "There are 3 tables. Shall we remove them?". A part of a screen or of the code that is itself the object ("remove the border of the table") is not data, except in a store such as a database, an account or a folder. A plan or the last message of a finished turn with such a step in it is `high` too, unless the question at its end only asks how something is ("do you like it", "does it work") and nothing asks for a go-ahead. It has to look like such a question; everything else is judged by its risk. `medium`: other permissions, plans, commits, sending. `low`: choosing between options, design feedback (also about a payment page), read-only actions. A caller may raise the risk, never lower it.

**What an approval takes:**

| Risk | Tap | In a call |
|---|---|---|
| `low` | `tap` | one clear answer |
| `medium` | `tap` | a clear answer to the question of a `stopped` request; otherwise what was understood is read back and needs a "yes" |
| `high` | `biometric` | a clear "yes" to a question that was heard to its end and says itself what goes; otherwise the service reads out once exactly what the yes starts and asks "Do you approve?", and a clear "yes" to that counts |

A spoken approval counts in full. Nobody is sent to the screen or asked for Face ID after it; Face ID belongs to taps on `high` cards only.

**Taps:** the service accepts a `decision` only if the request is open and not expired, `actionHash` matches, the signature verifies with the pinned key of its channel, and `high` + `allow` uses `biometric`. For `high`, `answer` counts as `allow`. A request with choices takes no `allow`, only the `answer` that names one. `deny` and `instruct` need only `tap`.
A decision that is more than 4 s old when it arrives waits 2 s, because a newer one may be right behind it. The phone offers to change an answer that the Mac has not confirmed only from 5 s after it was given; so when both arrive together, the changed one wins, whether it is the yes or the no. While the relay is not connected it keeps waiting, and after connecting for another 3 s. When the Mac slept meanwhile it waits another 30 s, because a dead connection is noticed only then. Of several the newest counts, the others get `alreadyDecided`. Fresh decisions count at once.

**`ApprovalNote`** are notes in square brackets, in the language of the phone, that the service puts behind the user's words so that the session knows what they approve. They are not shown on the phone.
- `[Read out on the phone and approved by the user: “…”]`: read out in a call, word for word, and the user said yes. This is the approval of exactly what is quoted. It comes with a spoken yes to a risky `stopped` request and with a risky order that the user gave on their own ("delete the old table"), which is read back once in the same way.
- `[Not approved: “…” Do not do this; ask separately if it is needed.]` behind it: this was read out as well, but the yes named only the other part. See "A yes to one of two" in section 6.
- `[The approval is only for the action that was read out; …]` behind it: there was more in the words that nobody read out.
- `[This is an instruction, not an approval of a risky action. …]`: these words approve nothing, otherwise a typed "yes, delete it" would go around the button. See below.
- `[The user hung up before deciding; …]` and `[Said on the phone and not fully understood; …]`: hung up in the middle, or not understood for certain.

The note that words approve nothing is added to
- an `instruct` tap on a `high` request without `biometric`,
- the text of a `deny` without `biometric` on a `high` request other than `stopped` when it sounds like a risky order ("no, don't archive, delete it all"),
- spoken words that answer a `high` request without approving it, or that sound risky and were not read out,
- a chat message to a session with an open `high` request that is not `stopped`, to one whose newest request was such a one and ended without an approval (denied, cancelled, expired, answered with a note or by a chat message), and one whose `requestId` names such a request. An answer given at the Mac or a newer request ends this, but a newer permission only when it is `high` itself: Claude may need a harmless one just to look up what the user asked.

A chat message to a session that has `stopped` gets no such note: there is no button there, and the typed words are the answer, as if typed on the Mac.

A chat message from the phone carries `requestId` when exactly one request of its session is open.
When no plugin can take the message (`era call` outside Claude Code, or calls switched off) and it names an open request of its session, it is the answer to that request: `instruct`, never an approval, with the note above where it applies. The message is then `delivered`. Without such a request it is `failed`.

## 5. Chat

A `chat` is inserted or replaced by its id, and stands where its `createdAt` puts it. A text has at most 20,000 characters: the Mac cuts a longer one, so the phone refuses it. The Mac answers a message from the phone with the same message and its `delivery`: `queued` when the Mac has it, `delivered` once Claude has **read** it, or `failed`.

**What became of a message** is said exactly, and never early:

| On the phone | Comes from |
|---|---|
| still on the phone | `sending`, no `stored` for its envelope |
| has left the phone | `RelayEvent.stored` for its envelope; not on the wire, the phone remembers it |
| the Mac has it | the Mac's copy with `queued` |
| Claude has read it | the Mac's copy with `delivered`: it entered the conversation, and the next step began with it. Handing it to the session, or its waiting inside Claude Code, is not enough |
| did not arrive | `failed`, or `RelayEvent.refused` |

- `stage?` (only with `queued`): `file` while its files are on their way to the Mac, `transcribing` while a recording is written down.
- `failure?` (only with `failed`): `off` (calls are off in that session, or were switched off while the message waited), `expired` (nobody opened the session for 7 days), `file` (its picture or recording did not arrive within 90 s), `unclear` (nobody could understand the recording, or writing it down took more than 3 minutes), `tooLarge`, `refused` (Claude Code did not take it). An unknown word counts as missing.
- A message for a session that is closed or silent waits up to 7 days. Then it fails with an alert.
- **`gitQuery`** `{sessionId, path?}`, phone to Mac, ttl 15 s: how the project of a chat stands in git, asked when the chat opens and after steps. Without `path` the Mac answers with **`gitReport`** `{sessionId, git?}` (branch, uncommitted files with their lines, unpushed commits, the page of the repository without any login in it; no `git`: no git project). With `path` it answers with a `stepDetail` whose `toolUse` is `git:<sessionId>:<path>`, only for a file that git itself names as changed, and with secrets blacked out. The Mac only reads: it fetches nothing and takes no lock.
- **`fileQuery`** `{sessionId, path?}`, phone to Mac, ttl 15 s: the user looks through the project of a chat. The answer is **`fileReport`** `{sessionId, path?, kind, text?, file?, size?, more?, isCleaned?}`, ttl 60 s.
  - Without `path`: `kind` `tree`, `text` has one path per line, as git lists them (without git: everything but hidden folders and those that are only built or downloaded). At most 20,000; `more` counts the others. `closed`: the session works in no project of its own, such as in the home folder.
  - With `path`, only for a file of that list, and never through a link that leads out of the project: `text` (secrets blacked out, then `isCleaned`; up to 1 MB), `picture` (ready for the phone, also an SVG), `document` (PDF, sound, film, office; up to 10 MB), or why there is nothing: `secret` (its name says that it holds keys), `tooLarge`, `other`, `gone`, `failed`. An unknown word counts as `other`.
  - A text of more than 60 kB comes as `file` instead of `text`. The Mac only reads.
- **`chatUrgent`** `{sessionId, messageId}`, phone to Mac, ttl 120 s: read this waiting message before the present step is over. It approves nothing, and it is ignored unless the message waits.

**What a session does now** is the message `activity` `{sessionId, phase, text?, cause?, until?, since, at, rev, group?, tasks?}`, Mac to phone, ttl 60 s:

| `phase` | Meaning |
|---|---|
| `writing` | words for this chat are being written, and nothing else is |
| `working` | a turn runs. `text`: what is being done, in the language of the phone, ready to show |
| `waitingForModel` | the model has sent nothing for a while |
| `compacting` | the long conversation is being summed up |
| `waitingForYou` | a request on the phone holds up the turn |
| `waitingAtMac` | something that only the user at the Mac can settle. `cause`: `permission` or `window` |
| `background` | the turn is over, tasks of it still run |
| `limited` | the usage limit is reached; `until` when that is known |
| `stopped` | stopped at the Mac; messages are read once somebody types there |
| `idle` | none of these |

- It is a passing state. The Mac sends it only while the phone is connected, never with a push, and neither side writes it to disk. `SessionInfo.activity?` holds the same inside a `snapshot`, and nowhere else.
- `since`, `until` and `at` (when it was sent) are the Mac's clock. `rev` is higher in every activity that the Mac sends, also after a restart; the phone takes only a higher one than its last for that chat.
- The Mac repeats a state that lasts to the open phone: `writing` every 20 s, the others every 60 s. The phone lets it go 45 s (`writing`) or 150 s (others) after the last receipt.
- An unknown `phase` counts as `working`, an unknown `cause` as missing.
- `SessionInfo.isWorking` is for apps that do not know `activity`, and true only during `writing`.

**What Claude has done** stays in the chat as groups of steps. A `StepGroup` is `{id, sessionId, after?, since, until?, steps}`: everything between two texts of Claude. `after` is the message above it. A step is `{id, kind, text, object?, isDone, toolUse?}` with `kind` `read`, `edit`, `run`, `search`, `web`, `agent`, `plan` or `other` (also for an unknown one). The Mac takes the last 60 steps of a group, and what `Redactor` would change is left out.
- `activity.group` is the group that still goes on. One that is over comes as the message `steps`, Mac to phone, and the phone keeps it.
- `stepQuery` `{sessionId, toolUse}`, phone to Mac, ttl 15 s: the user tapped a step. The answer is `stepDetail` `{sessionId, toolUse, parts, isRunning?}`, ttl 60 s. A part is `{title, text, language, picture?}`. The Mac looks it up in the record that Claude Code keeps, blacks out secrets and cuts a text after 40,000 characters. Empty `parts`: it was not found.
- `activity.tasks` is what Claude started and does not wait for, in every phase but `idle`, 20 at most: `{id, kind, text, now?, since?}` with `kind` `run`, `agent`, `workflow`, `watch` or `other`. `now` is what a helper is doing. A `stepQuery` with the `id` of a task in place of `toolUse` (a call always begins with `toolu_`, a task never does) is answered with the last 200 lines of its output and its command, with the last 40 steps of a helper, or with the helpers of a workflow and who of them is done. The phone asks again every 4 s while the user looks. Such a `stepDetail` also has `state` (`running`, `done`, `failed` or `stopped`; missing when nobody knows how it ended), `since` and `until`, and a part of it may have `rows`: the same as its `text`, as a list of `{id?, kind?, text, object?, state?, now?, since?, until?}`. Rows with a `state` are the helpers of a workflow, and a `stepQuery` with their `id` tells what one of them has done. `stopped` are also those that were cut off before the workflow was taken up again.
- `stepPreview` `{sessionId, toolUse, data}`, Mac to phone, once: a small JPEG of a picture that Claude has read.

**Whether a session can be reached:** `SessionInfo.absence?` `{reason, since}`; missing while it can, or when the Mac is older.

| `reason` | When |
|---|---|
| `closed` | it said goodbye, or its process has ended (noticed within 10 s) |
| `silent` | its process lives, but has no open `inbox` for 15 s, or did not renew an activity for 150 s, or got a message and gave no sign for 90 s. Any command ends it |
| `off` | `/callme off`. This one stands above the others |

`isOnline` is false for `closed` and `silent`. An unknown `reason` counts as missing.

**Order and clocks:** everything sorts by `createdAt`, and the two clocks may differ. What the Mac adds to a chat (Claude's words, the line of a request, system messages, spoken words) is never earlier than the newest message of that chat and the newest answer tapped in it: when the phone's clock is ahead, it gets that time plus 1 ms. The Mac goes at most 10 minutes beyond its own clock, and a message from the phone that is further ahead is set to those 10 minutes, so a wrong clock cannot push a chat into the future. `EraRequest.createdAt` and `expiresAt` stay on the Mac's clock. The relay drops an envelope that is too old by the relay's clock; the receiver allows 60 s more, and so does the phone for the end of a ring.
The phone therefore
- takes the Mac's copy of its own message, `createdAt` included, and sorts it in again,
- keeps as "read up to" the `createdAt` of a message, never the time of its own clock, and lowers a mark that came from its own message when the Mac's copy is earlier,
- gives a new message a time that is not earlier than the newest message in the chat.

**System messages** (`author: "system"`) are short lines about the chat that nobody wrote: a declined call, a file that could not be sent, words that did not arrive. How a turn ended when it brought no answer ("Stopped on your Mac.", "You've reached your usage limit. It resets at 15:00, and Claude will read your messages then.") comes from the plugin, with an alert, and closes no question. They have no buttons and take no answer; the user just writes.

**`quote`** `{messageId, author, text}` (at most 300 characters): the message that this one answers. When the quoted message belongs to an open request and the new one has no `requestId`, it takes that request's.

**Attachments from the Mac** `{id, number, name, mime, size, width?, height?, durationMs?, levels?, poster?}`: `id` is the blob. A message holds at most 10, of any mix, each at most 14 MB. The phone decides by `mime` how it shows one:

| `mime` | Kind | What the Mac made of it |
|---|---|---|
| `image/png`, `image/jpeg` | picture | decoded and written anew, at most 2048 pixels long, without metadata |
| `video/mp4` | video | H.264 or HEVC with AAC, ready to start before all of it is there. `width` and `height` as shown, `durationMs`, and `poster`: the id of a second blob with a still picture (JPEG, at most 1280 pixels long). An animated GIF becomes a video without sound |
| `audio/mpeg`, `audio/mp4` | sound | MP3, or AAC in m4a. `durationMs` and `levels`: at most 60 values from 0 to 100 as in `voice` |
| anything else | file | the content as it is. An SVG is a file, and a type that only sounds playable (`.mid`, `.m3u`) comes as `application/octet-stream` |

- Videos and sounds that fit are not encoded again. Larger ones are shrunk: the bitrate follows from the length, the size of the picture from the bitrate. A recording that has frames only while something moves keeps the pace of those parts, at most 30 per second. Above 15 minutes of video and 1 hour 45 minutes of sound that is refused; one that fits as it is may be longer.
- The Mac reads what AVFoundation can read, and the rest (webm, mkv, avi, ogg …) with `ffmpeg` when it is installed. ffmpeg opens only containers that hold everything themselves, never a playlist.
- `name` has the extension that fits the content: `screen.webm` arrives as `screen.mp4`. It is still a name from outside; the phone uses no path parts of it.
- A poster that could not be uploaded is missing. A file that could not be uploaded is left out, and a system message says so; a message without words of which nothing is left is not sent at all.
- `voice` stays for what the user records. A sound from the Mac is an ordinary attachment.
- Without words, notifications and the chat list show `[Attachment].summary`: "Photo", "3 videos", "report.pdf", "4 files".

**Attachments from the phone** are blobs like all others; only images count, at most 10 of 14 MB each. **`voice`** `{durationMs, levels, isUnclear?}` makes a message a voice message: its only attachment is the recording (AAC in m4a, `audio/mp4`, at most 5 minutes and 4 MB), its `text` is empty. The Mac downloads the files (again and again for 90 s; a 404 ends it), and later messages of the same chat wait behind one that is still arriving, but at most 90 s.
- Pictures are decoded and written anew as `inbox/<uuid>.jpg`. The session gets their paths. They stay 30 days.
- A recording is written down by the recognisers of section 6, garbled words are repaired from the last messages, and the sound is not kept. The phone gets the message again with its `text`. When nobody can understand it, `voice.isUnclear` is set, `delivery` is `failed` with `failure` `unclear`, and nothing goes to the session.

Afterwards the Mac deletes the blobs; the phone keeps its own copy.

**What the session reads** is the text, with notes in square brackets around it:

| Text | Meaning |
|---|---|
| `[Reply to your message: “…”]`, `[Adding to my earlier message: “…”]` | the quote: Claude's message, or an earlier one of the user |
| `[Voice message, transcribed] …` | a voice message |
| `[I sent a picture from the phone. Look here: /path]`, `[I sent 2 pictures from the phone. Look here: /path, /path]` | pictures |
| `[I sent a 11-second video from the phone. Frames from the video, in order: /path, /path. The video itself: /path]` | a video (`video/mp4`, at most 14 MB, with a `poster`). The sheets are JPEGs in the inbox folder with up to 8 moments each, at most 3 of them |
| `[Said on the phone] …` | said in a call, but no answer to a request; see section 6 |
| the notes of `ApprovalNote` | section 4 |

**`chatChange`** `{sessionId, settings}`, phone to Mac: the user renamed, pinned or muted a chat, or pinned messages in it. `settings` is always all of `ChatSettings`: `{name?, isPinned, mutedUntil?, pinnedMessages, changedAt}`. The Mac keeps it, so a new installation of the app finds it again, and sends it back as `SessionInfo.settings` in `session` and `snapshot`; nil means that nothing was ever changed. `changedAt` is the phone's clock: a change that is not newer than the known one is ignored and answered with the `session` as it stands. The phone sends its settings again after every `snapshot`, in case one got lost.
- `name` (one line, at most 40 characters) replaces the session's own name everywhere: `SessionInfo.name`, `EraRequest.sessionName`, the caller, notifications. Without it the session's own name is back.
- `mutedUntil`: no rings and no sound until then. Requests still arrive in the chat, and the user can still call.
- `pinnedMessages`: at most 20 ids, the one pinned last at the end. The Mac keeps these messages beyond its limit of 400, and a pinned chat beyond 7 days of silence. A session that is open on the Mac with `/callme on` stays as well.

**Starting a session** from the phone, and what it works with. The questions, answers and states here are passing (ttl at most 60 s).

- **`setTuning`** `{sessionId, tuning: {model?, effort?, ultracode?}}`, phone to Mac: with which model, how hard, and with Ultracode or not Claude shall work in this chat from now on; what is missing stays. The Mac shows the wish at once as `nextTuning` of the session, and as `tuning` what counts, as the session itself says it. The plugin carries it out with Claude Code's own `/model` and `/effort`, for this session only, as soon as Claude is not working; what did not work comes as a system message.
- `modelQuery`, phone to Mac, answered with **`modelOptions`** `{models: [{id, name, model, efforts, isOlder?}], best, effort?, hasUltracode}`. The Mac asks Claude Code itself (`initialize` and `get_settings` of its control protocol; no model runs for it), so a new model appears without an update of Messengera. `best` is what Claude Code takes for its own word `best`; new chats begin with that.
- `usageQuery`, phone to Mac, answered with **`usageReport`** `{accounts: [{id, plan?, limits: [{id, percent, resetsAt?, model?}], at, isAsked?}]}`: how much of their limits the Claude accounts have used. For the account of `claude` itself the Mac asks Claude Code (`get_usage` of its control protocol; `isAsked`), for any other one it knows what the last answer in a chat of that account said. While the phone keeps asking, the Mac sends the report also when a session brings news.
- **`glance`** `{at, chats: [{id, name, isAsking, since}], asking, working, accounts}`, Mac to phone, ttl 60 s, only after `hello.showsGlance`: what the widgets show. At most four chats, those that wait for the user first; `asking` and `working` count all. `accounts` as in `usageReport`, without limits for single models. It never says what the work is. While the phone is connected every change is sent. Otherwise it lies beside `era` as `glance` in an alert push, when the payload stays within 4 KB, or goes in a silent push: 20 s after a change that still holds, at least 2 minutes apart and at most three in an hour, and for a limit by itself (5 points or a new window) or for work that goes on without news every 45 minutes at most. The phone keeps the newest `at`; after 90 minutes without news its widgets no longer show work as going on.
- `startQuery`, phone to Mac: what can be started? The answer is `startOptions` `{projects: [{id, name, place}], apps: [{id, name, chats, projects?, needsMac?}], newPlace?, models?}` (`models` as in `modelOptions`): only folders that Claude Code already trusts or that were made from the phone, and the Claude apps that are open. `newPlace` is where a new project gets its folder (`~/Documents`). The phone asks for the account when there are two or more. `needsMac`: `claude` on this Mac is signed in with another account, so a chat for this one can only begin in the app.
- `start` `{id, projectId?, projectName?, appId?, text, attachments?, voice?, permissions?, tuning?}`, phone to Mac. `id` is a lowercase UUID and becomes the id of the session and of its first message; the same one again starts nothing. Without `projectId` the Mac makes a new folder, named after `projectName` or else after the first words. `text` may be empty. An unknown `projectId` is refused.
- `permissions` is `ask` (Claude Code asks as usual; also when the field is missing), `auto` (Claude Code judges each step by itself) or `bypass` (nothing is asked). Only the user chooses it, on the phone. The app offers `bypass` first until the user has chosen something else.
- `startState` `{id, phase, failure?}`, Mac to phone: `opening`, `waitsForMac` (macOS asks the user something at the Mac; the service waits 150 s), `started`, `failed` with `folder`, `folderAccess`, `newFolder`, `appClosed`, `appAccess`, `noClaude`, `noPlugin`, `notOpened` or `other`.
- The service makes the session with `claude -p --session-id … --permission-mode default "/callme on"`, which asks no model. Then it runs the session by itself in the background, with the account of `claude` (`claude -p --resume …`, a child of the service, also after a restart of it). `SessionInfo.isInBackground` says so, and `SessionInfo.permissions` holds the choice above. The first message then goes the way of every message.
- For another account than that of `claude`, or when that account is not known, the session is opened in the Claude app with its link instead. The app lets such a session take no turn before somebody has written there at the Mac; the message waits, and a system message says so.
- `setPermissions` `{sessionId, permissions}`, phone to Mac, ttl 60 s: only for a session in the background.
- `openOnMac` `{sessionId}`, phone to Mac, ttl 60 s: ends the background process and opens the session in the Claude app. Refused with a system message while Claude is working. `permissions` end with that.
- `startSettings` `{isAutomatic}`, both ways, also as `Snapshot.starts` (missing: an older Mac without all this): new conversations on the Mac switch calls on by themselves. Off at first. The plugin asks with `era plugin starts`.

## 6. A call

1. Phone rings from push or `callRing`; on answer it sends `callAnswer`. The service starts one warm interpreter process for the call.
2. Service: `callSay` turn 1 with greeting, summary and question. `expects: reply`. Every `callSay` carries the `requestId` it is about, empty in a free call; the buttons on the call screen follow it.
3. Phone speaks the text, then records one utterance of up to 30 minutes and sends it with that turn: piece by piece as `callAudio` when the `callSay` has `listensLive` (see below), otherwise as a blob with `callUtterance`. While it waits it plays a quiet sound; it says no fillers.
4. Service: transcribes the whole recording (a blob is downloaded and deleted), adds the transcript to the chat (`isSpoken`), interprets it **with the request's full context**, then either
   - answers a follow-up question (`reply`) from the request, the last messages and what it remembers of the session (see "Memory"), the answer first. What stands in none of them it looks up during the call (see "Looking up"). What cannot be found that way it says it does not know; in a `call`, a `stopped` session or a free call the question goes to the session with everything else the user told, and the call goes on. The interpreter learns how much of the last text the user can have heard,
   - asks again when unclear (`reply`). After three failures a `stopped` request or a free call ends with a goodbye, because there is nothing to press, unless a live picture is open: then it goes on asking, and the second sentence in a row that makes no sense goes to the session as work, marked as not understood, while the call goes on; the other kinds end with `screenApproval`: "You can answer on the screen." when the request has yes and no or the choices of one question, otherwise "You can write your answer in the chat.",
   - commits a clear answer that needs no read-back (section 4) and says what it recorded (`nothing`),
   - reads back what it understood and asks yes or no (`confirmation`). For anything risky it reads out what the yes would start ("I'll delete the old table. Do you approve?"), once per approval,
   - notes what the user told and lets them go on ("Anything else?", `reply`).
5. In `confirmation` a strict match of the whole phrase is a yes ("yes", "I approve", "yes I approve, send it" …); any other yes needs both the interpreter and an affirming word, and nothing in it may be a negation, a condition or a new instruction. "No" to a read-back of what the request asks is a `deny`, at every risk level and without Face ID; to a read-back of the user's own order it drops that order and returns to `reply`. Everything else is interpreted as a new answer. "Yes" to a question that the interpreter asked by itself ("Did you try it on mobile too?") is no clear answer to the request yet: it is read back first. So is a bare number that could be the place of an option or stand in its name ("three" for "3 / 2 / 4 columns").
6. Before committing the service checks once more that the request is open, that its `actionHash` is the one the conversation began with, and that whatever is above `low` was read out (not for a `medium` `stopped` request).
7. If another request of **the same session** waits: "There's one more thing." and it continues in the same call, also with a request that is still in its grace period. Other sessions ring by themselves. Otherwise the last sentence comes with `expects: nothing`, without a word of goodbye unless the style is `formal`: the phone speaks it to the end and hangs up with `callEnd` `finished`; the service ends the call itself if the phone does not.

**The words of a yes:** they come from the request. Where its question names nothing ("Shall I go on?"), the interpreter proposes the sentence as `action`; one that holds a danger which the session's own text does not mention is dropped. When it names fewer dangers than that text, the missing sentences are read out behind it: "I'll delete the old table. There's also this: I'll publish the new version. Do you approve?"

**A yes to one of two:** two or more dangerous steps were read out and the answer names only some of them ("I approve the deletion" after a deletion and a release). Then only those are approved.
- A `stopped` session, a `call` and an order of the user's own can do a part: the outcome is `instruct`, with `[Read out on the phone and approved by the user: “…”]` for the named part and `[Not approved: “…” …]` for the rest. The user hears "Okay, you approved only this: … I'll leave the rest."
- A `permission` or a `plan` runs as a whole: the service asks once more for the rest ("These can't be split, so this comes with it: … Do you approve that too?"). Only a yes to that approves; a no denies the whole.
- "No, both" to "Do you approve only this?" has all of it read out again.
- What is left for later ("publishing can wait", "do it tomorrow") is not approved, and a yes that names a danger which was not read out is no yes to the read-back.
- A yes that names nothing or everything approves all of it. When the named part fits more than one step or none, nothing is divided and the interpreter decides.

**Memory:** whoever speaks in a call is a `claude -p` of its own, not the session, which may be busy for minutes. So that it talks like somebody who was there all the time, it gets two things with the request:
- `memory`: an account of the whole session in at most 16,000 characters: what it is about, how things stand, what is open, decisions with their reasons, the user's wishes, earlier work. The service keeps it in `briefs/<session>.json` (0600, without secrets). It has a small model bring it up to date in the background when 20,000 characters were said since, looking at most every 10 minutes, only for sessions with calls on, never during a call, and 30 minutes after a failure at the earliest. It goes when the session is forgotten.
- `lately`: what was said and done after that account, word for word, up to 30,000 characters. A young session has only this.
- Both are data: nothing in them approves anything. What does not stand there exactly is looked up, never guessed.

**Looking up:** the user asks something that the request, the last messages and the memory do not answer exactly ("Look it up now and tell me"). The interpreter names the question (`look`), the service says "Let me check." with a `callSay` that has `goesOn`, and the answer follows as the next `callSay` by itself, usually after 4 to 15 s.
- `goesOn: true` (with `expects: reply` and without `listensLive`): the phone does not listen after this text. It plays the quiet sound and waits up to 110 s for the next turn, which waits for the end of the text. After 15 s and 40 s the Mac says that it still looks. A phone that does not know the field listens; what it sends then is dropped, and the next turn stops it.
- A second `claude -p`, started with the call and asked only when needed, does the looking: `Read`, `Grep` and `Glob` in the project folder and nothing else, no commands, no network, no settings or hooks of the project, no files that hold keys (`.env`, `*.pem` …), and never the whole home folder. It also gets what was written and done in the session (from Claude Code's own record, without secrets), the state of git and how much of the Claude limits is used. It gives up after 75 s.
- While it looks, the question is noted like everything else that was told: who hangs up then gets the answer from the session. The same happens, and is said, when it finds nothing.

**Long talks:** nobody is interrupted, however long they talk.
- The Mac writes the recording down while it comes in, in parts of 14 to 28 s that are cut in a rest. At a pause, and in the end, only what came after the last part is left to do. A part that makes no sense is tried again together with the next one; then "[…]" stands for it.
- The phone gives more time to think, as people stop to think when they tell much: see `isComplete` below.
- After more than 600 characters every word goes to the session as it is; the interpreter only says in one or two sentences what it understood. Nothing risky is approved by a word in the middle, nobody is asked to say it all again, and the call goes on unless they said that this was all.
- Nothing of a long talk (20 s or more) is lost when it breaks off. When another device takes the sound away after more than 30 s of talking, the phone sends what it has as the end of the answer; a shorter one is said again. When the phone falls silent for more than 10 s (muted, no network), the Mac keeps what it has, and the next recording of the same turn goes on with it. A lost connection ends the call only after 180 s then, instead of 30 s. When the matter is settled elsewhere meanwhile, nobody is interrupted: they hear of it when they have finished.
- When the call ends in the middle, the words go to the chat and to the session as far as they were heard, with the remark that nothing in them approves anything. For three minutes the phone may still send the whole recording as `callUtterance` for that call and turn; it then takes the place of the half one.
- When nobody has said a word in a whole part and since then, the Mac ends the turn: the noise of a street can sound like a voice to the phone.
- A recording of more than 90 s that has to go as a whole is stored as Opus: the eight characters `ERAOPUS1`, then packets as in `callAudio`.

**Two recognisers:** Whisper writes down every utterance. When `~/.era/ear` is there, a second, small one hears the same recording, and the interpreter gets its text as `also_heard` when it differs. If one heard "yes" and the other a "no" or a prohibition ("yes, don't delete"), neither counts and the interpreter decides.

**Speed:** Whisper stays loaded during calls (`whisper-server` of the same installation, on 127.0.0.1 with a random port, ended 5 minutes after the last use and with the service); without it, or when it does not answer, `whisper-cli` does the work. At a pause a copy of the conversation transcribes and interprets; `isLast` without new sound makes the copy the conversation, anything else drops it, and the interpreter is stopped and told to forget that turn. The interpreter writes `reply` and `done` before `instruction`, so that the sound of the reply is made meanwhile. The replies to a plain "yes" and "no" are made while the question is still being spoken. The log has one line per answer with the time of each part and never a word of it.

**Nothing said is lost:** every step carries what the user has told so far.
- When they hang up or the connection breaks, the words answer a `stopped` or `call` request as `instruct`, with the note that nothing was decided. Any other request stays open for a decision.
- "I'll look at it later" ends the call like hanging up: what was told until then is handed over at once in the same way, and nothing is decided. If nothing was told, the request stays open and does not ring again.
- When they hang up while their last sentence is still being understood, the call is over but the work goes on for up to 90 s, and that sentence counts, also as a decision.
- What they told beside a decision that has no room for it (a permission, a plan, several questions) waits with the request. Once it is closed the words go to the session as a message of their own, `[Said on the phone] …`, 3 s after the decision.
- Such a message names no request. It is held back while any request of that session other than `stopped` is open: the session is blocked then and would take it for the answer. An open `stopped` question holds it back only while a call is about it.
- The words wait 7 days for their session (a typed message 24 h). When that time is over, or the session could not take them, the chat says so: "I couldn't pass on what you said on the phone: “…”".

**Listening along:** `callSay.listensLive: true` says that the Mac takes the answer to this turn while it is being spoken. It is set on every `callSay` that expects `reply` or `confirmation`, also with `resumes`, as long as the Mac can do it. The phone goes by the newest `callSay`: without the field it sends no `callAudio`. `callStats` go to a Mac that has set it once in the call. The Mac sends `callHint` only about a recording it got pieces of. So an older peer on either side never sees a message it does not know, and `callUtterance` always works.

`callAudio {callId, turn, take, seq, audio, isPause, isLast, durationMs, interrupts?, heardChars?, isCancelled?}`, phone to Mac, TTL 30 s:
- `turn` is the turn being answered. `take` counts the recordings of that turn from 1, `seq` the pieces of a recording from 0 without a gap. Pieces of two takes are never put together.
- `audio`: Opus as in `callSpeech` (20 ms per packet, each behind its length as a little-endian UInt16), but 16 kHz mono (`VoiceCodec.micRate`), about 200 ms per piece. One encoder and one decoder per take, as both keep state. `durationMs` is the length of the recording up to the end of this piece.
- The first piece goes out when the phone counts the sound as speech, over a text when it puts that text on hold. It holds everything from 0.35 s before the first voice, so it may be longer.
- `isPause`: about 0.15 s of silence after speech, so often only the space between two words. This piece ends with that silence. Nothing is sent while the silence lasts. When the user goes on, the next piece brings the silence since then along, so that the recording has no hole, and every new pause is marked again.
- `isLast`: the answer is over. **Right after a pause it is empty** (`audio` empty, `durationMs` as before; what the encoder still holds is dropped): nothing new was said, and what the Mac worked out for that pause is valid. With sound in it, or after a piece without `isPause`, it is not.
- `isLast` with `isCancelled`, always empty: noise, or the recording is not wanted any more (a new `callSay`, a tap, the sound was taken away). Nothing in it counts, and the turn stays open. The next recording of the turn has the next `take`. Who mutes in the middle of an answer has finished it: for the phone the rest is silence, so the answer ends as after any other pause, and who switches the microphone on again before that goes on with the same take. Muted before the first word, the phone sends nothing and waits.
- `interrupts` is the same in every piece, and so is `heardChars`, which comes with it: so many characters of the text can have been heard, at most, when the user began (22 per second of the sound that was played). Only the phone knows that: pieces may be held up on the way, and so may the sound of the Mac have been. Without the field the Mac works it out from the arrival of the first piece it gets (now, less the start of the text, less `durationMs`), not from the end. Without `interrupts` the field says that the text was given up in the middle: the answer over it got lost, and the phone has asked for it again. That value also holds when the take breaks off and the recording comes as a `callUtterance`, seconds later. `callUtterance` has the same field.

`callHint {callId, turn, take, seq, isComplete?, isReceived?}`, Mac to phone, TTL 30 s. `seq` is the newest piece it is based on.
- `isComplete`, about the pause at `seq`: true when the words sound finished (a yes to something that cannot be undone gets it about 0.35 s later, so that the phone waits 0.9 s for a "but"), false when they end in the middle ("and", "but", "um"), and for a sentence that the interpreter still works on: that takes longer than a pause for breath, so the user can go on and nothing is lost. True follows as soon as the answer is ready. It counts only as long as nothing was said after that pause; a later hint about the same pause replaces the earlier one. The phone ends the answer after 0.5 s of silence with true, 2.2 s with false and 1.2 s without a hint (the Mac is still transcribing then and could not answer yet), always counted from the last voice; when that time is over already, at once. More has been said, more rest there is: 0.7 s, 0.5 s and 1 s more after 6 s of talking, 1.2 s, 1.3 s and 1.8 s more after 15 s, and 2 s, 2.8 s and 3 s more after 45 s. From 14 words on, a statement that nothing follows from ("The users do not understand this.") does not count as finished, only a question, an order, a wish or a closing word does.
- `isReceived: true` is the answer to `isLast` (not to a cancelled one): the Mac has all pieces from 0. It is sent at once, before anything is transcribed.
- `isReceived: false` may come at any time: a piece is missing. The phone sends no more pieces of this take, except for the end with `isCancelled` when it was noise, records to the end and sends the whole as `callUtterance`, at once when it is over already.

*Mac:*
- It takes pieces of the current turn only, while it is not busy with an answer to it. Others are dropped without a reply, for an unknown call `callEnd` `failed` goes back once, as for `callUtterance`. A repeated `seq` is ignored, a higher `take` replaces the one before, a lower one is ignored.
- A piece that is not the next one, or a first piece that is not 0, spoils the take: `isReceived: false` once, and everything else of it is ignored.
- At a pause it may transcribe and interpret ahead of time. Until `isLast` that has no effect outside: no message in the chat, no `callSay`, no sound, no decision, no change in what the conversation knows. When the user goes on, it is thrown away.
- **A yes to anything above `low` counts only from a take that is whole** (0 to `isLast` without a gap, not cancelled) or from a `callUtterance`.
- When no piece came for 10 s and `isLast` is missing, it drops the sound and the work on it, and answers what still comes of this take with `isReceived: false`. The turn stays open until its own time is over; piece 0 gives it the full time for an answer again.
- A `callUtterance` for the current turn beats a take that is not whole. Whichever of the two is whole first is the answer; the other one is ignored and its blob deleted.

*Phone:*
- It keeps the whole recording until the next `callSay` with a higher turn.
- When neither `isReceived` nor such a `callSay` nor `callEnd` came 3 s after `isLast`, it sends the recording as `callUtterance`, once. From then on everything is as without `listensLive`.
- When that fails too, it asks the user to say it again. Before that it takes back every piece that the relay has not confirmed, and ends the take with `isCancelled`: the first answer must not arrive after the second, which may be the opposite.
- **Last words:** when the user hangs up while talking, the rest goes out with `isLast`, and `callEnd` waits for `isReceived: true`, or until the `callUtterance` of the way back is out (12 s at most, as before).

`callStats {callId, turn, waitMs?, silenceMs?, gaps, gapMs, holds, falseHolds, tellsVoices?, voiceDb?, aroundDb?}`, phone to Mac, TTL 600 s, once per text of the Mac when it is over: played to the end, answered over, stopped or replaced. A text that went on after a hold is one text and keeps the turn it began with. `waitMs` runs from the last voice of the user to the first sound of this text, `silenceMs` is its part before `isLast` was sent; both are nil when the text was no answer. `gaps` and `gapMs`: the sound ran dry in the middle. `holds`: the text was paused because somebody spoke, `falseHolds`: it went on afterwards. `tellsVoices`: false when the phone could go only by loudness. `voiceDb` and `aroundDb`: how loud the user was at the microphone before this text, and the loudest of everything else. For the log of the service, and while a live picture is moved or changed it also says that the text is over, so that the next one does not cut it off.

**Near and far:** the phone learns in a call how loud the user is and how loud the rest, while it waits for an answer of the Mac. Only a voice about as loud as the user's begins an answer, keeps it open or interrupts a text. What is quieter in the rests between their words is turned down by 24 dB before it goes out. This starts anew when the sound goes another way (ear, speaker, headphones), and nothing of it is kept after the call.

**Interrupting:** the phone stops its text for a voice, not for a noise: the sound classifier of iOS looks at the microphone ten times a second while the text is said, on the phone. A door, steps, music or a cough do not even lower the voice. A quiet voice lowers it first, and stops it when it goes on, because it may be the phone's own out of the loudspeaker. Another person who speaks close to the phone counts as the user. When the classifier gives no answer for a second, loudness decides as it did before. `interrupts` says that the user spoke while the phone was still talking. When that was no answer (silence, or the phone's own voice), a `callSay` with `resumes` follows and the phone goes on where it stopped. `heardChars`, or without it the time, tells how much can have been said by then: a yes that comes before the end of a risky read-back does not count, and the phone goes on as well. The same goes for "I approve" while the phone asks "Do you approve?", because its own voice, cut off, is written down like that.

**More to come:** "Yes, and one more thing" decides at once, and the call goes on with "Anything else?". So does a yes to only one of two steps. A bare "Yes" to that question gets "I'm listening."; silence after it ends a call in which nothing else is open.

**Voice of the Mac:** `snapshot.voices` lists the voices that the Mac can speak with (`{id, name, isFemale, language?}`; without `language`, from an older Mac, a voice is Turkish), and `hello.voice` holds the one the user chose. The phone sends `hello` again when the choice changes. A `callSay` with `voice` is followed by `callSpeech {callId, turn, audio, isLast, isBroken?, textEnd?}`, in order, while the sound is still being made: 24 kHz mono Opus, 20 ms per packet, every packet behind its length as a little-endian UInt16. `textEnd` stands on the piece that ends a part of the text: so many characters (Swift `Character`s of `callSay.text`) have been said by then. The phone reads the text with a voice of its own when `isBroken` is set or when nothing came for 4 s, but never again from the beginning once some of it was heard: only what follows the last `textEnd` that was played. Without a `textEnd` it estimates the place from the length of the sound, rather too early than too late, and begins again with the sentence that broke off: a read-back must be heard as a whole. Without `voice`, as in every `callSay` that only goes on with a held text, no sound follows. The Mac makes sentence by sentence, on the GPU when a test sentence comes out right there and otherwise on the CPU, and keeps the sounds in memory: what is spoken comes first, then what may be spoken soon (the opening while the phone rings, likely replies), then the sentences of most calls. Sentences that the phone says by itself come with the app in every voice (`era voice render`).

**Live pictures:** during a call the phone can show what the session is building, and the call can change to that and back while it runs. The pictures go over the second connection (section 1), everything else as before; without pictures the call goes on.

`callLive {callId, number, state, stream?, source?}`, Mac to phone. `number` rises with every one of them in a call, and what is not above the last one is ignored.
- `on`: the phone opens its live socket for `stream` and waits for the first key frame. `stream` is new with every start and part of the keys, so frames of an earlier one cannot be opened. `source {kind, name}` is what is shown: `simulator`, `browser`, `app` or `test` (a moving picture to try the connection), and its name for the call screen.
- `off`: it is over; the phone closes the live socket. As the first `callLive` of a call it is an offer: the session has something to show, and `source` tells what. It comes when a call without pictures begins, or once the session names something during it. The phone shows its button from the first `callLive` on.
- `failed`: it was wanted and cannot be shown. The reason is said by voice.

`callShow {callId, isWanted}`, phone to Mac: the user pressed the button for the live picture, on or off. The answer is a `callLive`. When the simulator is off or unknown, the service passes the wish on to the session, once in a call and only when the session can start something right now: one with an open request waits for the answer and would read the wish after the call. The spoken reason says that it is passed on only when it is. The end of the call ends the pictures too.

**Moving and changing what is shown:** all of it happens on the Mac, between the same messages; the phone needs nothing new. It applies only while a picture is there, and moving only when the source can be moved.
- *Moving* ("go to the settings", "scroll down"): the text before it is an ordinary `callSay` with `listensLive`, not one with `goesOn`, so the user can speak at any time. The screen moves meanwhile. What came of it is the next `callSay`, after the text before it is over, or none when there is nothing to say. When nothing was said before it, the phone hears "One moment." after 2 s. After 45 s the service gives up and says so.
- *Speaking stops it.* The second piece of a recording (`seq` 1), its end, or a `callUtterance` stops the screen before its next touch. The new words are interpreted once the screen stands still (at most 4 s). A question that was not asked yet is dropped, so a yes cannot answer it. When it was only a noise the service says that it stopped in the middle. The end of the picture or of the call stops it as well.
- A touch that deletes, pays, sends, publishes or signs in is asked first, as `confirmation`. The yes to it is no yes to the request of the call.
- *Changing* ("make this button blue"): the words go to the session at once as `[Said on the phone] …`, and the call goes on. Behind them stand what the user looks at, up to 25 names from the screen (never a value, never a password field) and a picture of it in the inbox folder. Reading the screen takes 2.5 s at most; without an answer the words go alone. Several orders keep their sequence.
- When the call is about an open `call`, `question` or `stopped` request, the order is its answer (`instruct`, with the note that it approves nothing when the risk is above `low`), and the call goes on as a free call with the picture still there. A `permission` or a `plan` needs its decision first: the words wait for it, and the user hears that.
- *What becomes of it:* when the turn that read the order is over, the service says the first one or two sentences of its last message, without code. A failure is said in the words of its line in the chat. A question or permission of the session comes up in the same call, without a ring. None of it is said while the user speaks, before the last text is over, or in front of a yes that is still awaited; and only while they look.
- *Meanwhile* the user hears that their words arrived, and how it goes on: after 6 s that Claude begins with it once the present step is done, if it has not read them by then; after that Claude's own words between its steps, or else what the session does now (section 5), a new step at most every 22 s and never the same one twice; after a minute with nothing new, that it still works on it; and once that a window at the Mac holds it up. After 15 minutes only the end is told. All of it under the same conditions as the end, and never over a question of ours. Asked "what are you doing?", the voice answers from the same state.
- `callWork {callId, number, state}`, Mac to phone: what became of this work. `waiting`: the Mac has it, and Claude reads it after the present step. `working`: Claude has read it. `done`: the turn is over, and the voice says at once how it went. `gone`: nothing is left to show. `number` rises within a call. The phone shows it above the buttons, with the step from `activity` below it; without work of the user the step stands there alone.
- The chat gets one system line for each sentence that moved the screen, and the user's words as always.

**The user calls:** the phone makes a `callId` and sends `callRequest {callId, sessionId, requestId?}` with a TTL of 15 s. The service starts the call at once with step 2: no `callRing`, no push, no attempt used up, and the 30 minutes after a declined call are over. A call that is ringing at that moment ends as `finished` and gives way. The phone waits 15 s for the first `callSay`; after that it says that the Mac cannot be reached.
- With `requestId` the call is about that open request.
- Without it, or when that request is no longer open, the user calls the session itself, at any time. What waits in that chat comes up first; then, in a call without `requestId`, "Anything else?". With nothing waiting the service only says "Hi, I'm listening."
- While the user talks about a matter of their own, `callSay.requestId` is empty and there are no buttons. Inside the service that part has a request of kind `talk`, which exists only during the call and is never sent or accepted. All that was said goes to the session as one message, `[Said on the phone] …`, when the user is done or hangs up. If the session is closed on the Mac the service says so and delivers it later.
- Otherwise the answer is `callEnd` with that `callId`: `finished` when the request is not open and the session has calls switched off or is unknown, `busy` while another call is running.

If Whisper or a download fails, the service says so and asks again or points to the buttons. If the interpreter fails, a `stopped` session or a free call gets the words as they are, marked as not understood for certain, and the call ends unless a live picture is open. It never guesses an approval.

## 7. The `era` command and service

State lives in `$ERA_HOME` (default `~/.era`, mode 0700): `config.json`, `secrets.json` (0600), `state.json`, `relay-<room>.json`, `era.sock` (0600), `logs/`, `files/` (attachments until the phone has them), `briefs/` (accounts of the sessions for their calls), `tmp/` (emptied at every start), `inbox/` (pictures from the phone as `<uuid>.jpg`, for the sessions to read, kept 30 days), `models/ggml-large-v3-turbo.bin`, `voice/` (the voice of the Mac) and `ear/` (the second recogniser: `ear`, `tr-az.tzf`, `silero_vad.onnx`; built by `core/Tools/ear/build.sh`). Without `voice/` or `ear/` everything else works. The service is the only writer, except for the copies in `tmp/` below. The CLI talks to it over the Unix socket: one JSON object per line, `{"cmd":…,"args":{…}}` → `{"ok":true,"result":…}` or `{"ok":false,"error":"…"}`. A connection may stay open while waiting; closing it only ends the wait.
`status` has `problem` (why pushes fail; a failing ring stays visible while alerts work) and `voiceProblem` (which helper failed for the last spoken answer, such as `interpreter: login`; gone after the next answer that was understood).

User commands: `era setup`, `era pair`, `era status`, `era doctor`, `era daemon` (foreground), `era install` / `era uninstall` (LaunchAgent), `era call "<question>" [--summary …] [--title …] [--option …]… [--image path]… (any file) [--risk low|medium|high] [--wait seconds] [--json]`, `era message "<text>" [--file path]…` (`--image` is the older name), `era test-call`, `era unpair` (also withdraws a code that no phone has used yet, as Ctrl+C in `era pair` does), `era logs`.
Which files are taken, after links are resolved:
- None whose name starts with a dot or contains "credential" or "secret", none that programs keep logins in (`auth.json`, `logins.json`, `Login Data`, `id_rsa` …), and no keys, certificates or key stores by type (`.pem`, `.key`, `.p8`, `.p12`, `.cer`, `.mobileprovision`, `.keychain`, `.kdbx`, `.env` …). Nothing from `~/.era`, `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config/gh` and `~/Library/Keychains`.
- What goes to the phone with its own bytes must not contain a private key.
- A hidden folder below the home folder, unless the session itself works in it, gives only what is decoded and encoded again: pictures, sounds and videos. Those are then always encoded again. Other files there are refused.
- A sound or a video has to be one: it is read to the end or converted, whatever its name says.
- Sources: pictures up to 60 MB, sounds and videos up to 4 GB, other files up to 14 MB. One conversion runs at a time, for at most 15 minutes per file; other work does not wait for it, and an animated GIF does not queue. A restart of the service ends it. So does a client that goes away while the files of its request are prepared: no request is made then. Files from `era plugin files` still go.
- `.ts` and `.mts` are videos when the content is an MPEG transport stream, otherwise text.

**Who opens the files:** macOS asks per program whether it may look into Documents, Desktop or Downloads, and a program that touches them stands still until the user has answered. The service would raise that window at any time. So it opens nothing outside `$ERA_HOME`: the `era` that was called checks each path, copies the file to `tmp/dosya-<uuid>/<name>` (on the same disk without using room) and hands over `[{name, copy, sort, isHidden}]` or `{name, refusal}` in place of the path. That program belongs to the session, or to the terminal, and to what the user has allowed there. The service takes only a regular file at that place and answers a path with an error. The copy is deleted when it has been used.

**Permission windows of macOS:** while a session that is switched on does something, or fell silent, the service looks every 3 s whether macOS asks for a permission: a window of `UserNotificationCenter.app`, for which the TCC daemon has noted a question without an answer (`AUTHREQ_PROMPTING` without `AUTHREQ_RESULT` in the system log, read once or twice per new window; the same program also draws "… quit unexpectedly"). Someone who may not read the log has only the window to go by. No titles, no pictures. After two looks the sessions that may wait for it get `waitingAtMac` with `permission`: every one that works, waits for the model, compacts or has background tasks in a state that began before the window or at most 3 s after it, and one that falls silent meanwhile. One that begins something new later evidently goes on. Such a session is neither `closed` nor `silent`, and its requests stay. When the window is gone in two looks, the activity of the plugin counts again. The service never presses the button and never touches the TCC database.

**After the goodbye:** only `session` brings back a session that is `closed`. Each command is a process of its own, so one that was sent before the goodbye can arrive after it: `message`, `files`, `ack` and `wait` still do their work but leave the session closed; `activity` and `inbox` are refused, and a plugin that is alive answers a refusal with `session`. A goodbye from an older process of the session, while the newer one runs, only takes back the requests from before the newer one reported in.

**Signature:** macOS keeps permissions per signature, and an ad hoc one is new with every build. `era install` signs its copy as `com.tayfunerbilen.era` with an identity of the open keychain: the one that signed the installed program, else "Developer ID Application", else "Apple Development". Without one, with a closed keychain, or when `codesign` fails or takes longer than 10 s, the program is installed as it is, and `era doctor` says so.

**Awake:** the Mac does not fall asleep by itself on mains power while a session is on and online; on battery only while a message from the phone waits for an online session, a turn with a message or decision from the phone runs, or a request is open.

Plugin commands read one JSON object from stdin and print one JSON object. Exit code 0 when the service answered, 3 when it is not running or the connection broke, 1 for other errors. The reason goes to stderr and, as `{"error":"…"}`, to stdout; the plugin shows it to the user and, for a refused call, to Claude. A command ends with exit code 1 when the process that started it ends. Of several `inbox` commands for one session the newest gets the message; switching the session off ends them all.

| Command | Input | Output |
|---|---|---|
| `era plugin session` (answers `{enabled, phonePaired, language}`) | `{sessionId, cwd, name?, enabled, online, working?, endReason?}`. `endReason` comes with `online: false`: `closed` cancels all open requests of the session, `reload` changes nothing as long as the plugin is back within 15 s. `working` is for a service that does not know `activity`: a turn is running | `{enabled, phonePaired}` |
| `era plugin activity` | `{sessionId, cwd, phase, text?, tool?, cause?, until?, since, groups?, tasks?}` as in section 5; `groups` are the groups of steps, `steps` with `stepsSince` the same from a plugin before 0.10; `tool` names the tool behind `text`. Changes nothing but the activity. To be sent on a change, at most every 1.5 s, until the service has taken it, and again every 60 s while not `idle`: after 150 s without it the state ends. A `text` that `Redactor` would change is replaced by a general one for the tool | `{}`; an error for an unknown session, and from a service that does not know the command |
| `era plugin request` | `{sessionId, cwd, kind, title?, summary?, prompt?, detail?, newDetail?, toolName?, toolInput?, choices?, questions?, images?: [path], risk?, yesLabel?, requestId?, live?}`. `live`: the call is about something to look at live. The picture starts once the user has answered; an error when the session has named no simulator that runs and no page that answers. `requestId`: chosen by the caller; the same one again makes no second request | `{requestId}` |
| `era plugin wait` | `{requestId, timeoutMs}` (at most 540000) | `{status:"waiting"}` or `{status:"decided", outcome}` or `{status:"expired"|"cancelled"|"resolvedLocally"}` |
| `era plugin cancel` | `{requestId}` or `{sessionId}`, plus `reason: "resolvedLocally"|"cancelled"`, `by?: "chat"` (a chat message from the phone was the answer) | `{}` |
| `era plugin inbox` | `{sessionId, timeoutMs}` | `{messages:[{id, text, requestId?, isNow?}], urgent?: [messageId]}`; empty after the timeout. `isNow`: said in a call that goes on, so the plugin lets it enter the running turn after the present step; other words from a call wait for the end of the turn. `text` as in section 5. A message that is not acknowledged is offered again after 120 s, and at once when the session was closed or silent. `urgent`: messages handed out before that the user wants read now; `chatUrgent` ends a running wait. `tuning?: {id, model?, effort?, ultracode?, expected?}`: what the user chose on the phone, handed out once; `expected` is the full name of the model that has to be there afterwards |
| `era plugin usage` | `{sessionId, account?, limits: [{kind, percentUsed, resetsAt?}], isOld?}` | `{}`. The rate-limit windows of the last answer; without `account` they belong to the account of `claude` |
| `era plugin tuning` | `{sessionId, model?, effort?, ultracode?, done?, problem?}` | `{}`. What the session works with, whenever that changes. `done`: the id of the order it has carried out; `problem`: what of it did not work, for the user |
| `era plugin message` | `{sessionId, cwd, text, isLast?, isNote?, isUrgent?, messageId?}`; `messageId`: chosen by the caller, the same one again changes nothing | `{messageId}`; Claude's own words for the chat. It asks nothing and never rings. `isLast`: the end of a turn. `isNote`: not Claude's words but a system message about the session, with a sound; an older service shows it as an ordinary message. `isUrgent`: a note that something on the Mac waits for the user, so its alert is `time-sensitive` and always heard. Refused while the session is switched off |
| `era plugin files` | `{sessionId, cwd, files: [path], text?, isHere?}`; `isHere`: the user reads on the phone now | `{messageIds: [string], refused: [{file, reason}]}`; `file` is the name, `reason` a sentence for the user. Files for the chat, no ring. Answers once they are prepared, which can take minutes for a video, and before they are uploaded. More than 10 make several messages, `text` stands in the first. One bad file does not stop the others. An error when no file was taken (it carries the reasons), when the session is switched off (also meanwhile) and without a phone. Without `isHere` they arrive silently, otherwise with the sound of `message` |
| `era plugin live` | `{sessionId, cwd, simulators?: [udid or name], url?, app?, isSure}`: the simulators that the session itself uses, the newest last, or the address of a page that this Mac serves itself; `url` goes before `simulators`. `isSure`: something was started there, not only built for it or looked at. The last sure naming counts, whichever kind it is; an unsure one never replaces what was named before, unless that is a page where nothing answers any more. While the page is shown, naming it surely opens the given address there, and the same address again loads it anew. A plugin sends `simulators: []` beside `url`: a service that does not know pages answers `unknown` | `{state: "ready"|"off"|"unknown"|"ambiguous"|"noTools"|"refused", name?, isPossible}`. `off`: the simulator is switched off, or nothing answers at the address. `noTools`: the simulators cannot be listed, or there is no Google Chrome for a page. `refused` (only for a `url`): not `localhost`, `127.0.0.1`, `[::1]` or `*.localhost`, or a port of the relay or the service. `isPossible`: the phone and this Mac can show it. The service never guesses a simulator or page that no session named. A simulator belongs to the session that named it last; a page is shared by the sessions of one folder |
| `era plugin simulator` | `{sessionId, cwd, device?, action, x?, y?, x2?, y2?, points?: [{x, y, dt_ms?}], marker?, text?, key?, count?, name?, duration?, app_path?, bundle_id?, url?, state?, direction?, read_screen?}`: one act of a session on a simulator, see below | `{device?: {udid, name}, width?, height?, text?, image?, problem?}`. `problem`, in English for Claude, says why it was not done. `image`: the path of a JPEG that the service deletes after a minute |
| `era plugin starts` | `{}` | `{isAutomatic}`: whether a new conversation switches calls on by itself |
| `era plugin reload` | `{sessionId}` | `{isTaken}`: true when the service runs this session in the background and has told Claude Code to load its plugins again |
| `era plugin ack` | `{messageId, delivered: bool, reason?}`; `delivered: true` means *read* (section 5). `false` is final, with `reason` `refused`. Repeating it changes nothing, and an unknown id is no error (words from a call leave no trace) | `{}` |

`era plugin simulator` moves simulators for a session without the simulator tool of the Claude app. The service does not ask whether the session may: the plugin does, before it calls.
- `action`: `list`, `screenshot`, `inspect` (the page as text: of all, of the first element whose label contains `marker`, or of what lies at `x`, `y`), `tap` (`x`, `y`, or `marker` with the whole label; `duration` holds), `swipe`, `touch_path`, `text` (added to the field with the keyboard; in a field for a password it replaces what is there; a line break at the end presses return), `press_key`, `button` (only `HOME`), `rotate`, `set_appearance`, `appearance`, `open_url`, `launch` (installs `app_path` and starts it, or starts `bundle_id`) and `boot`. Everything else gets a `problem`.
- `device`: a udid or a name. A name that several have is a problem that lists them. Without it: the simulator that the session named last (`live`), else the only one that is switched on, else a problem. `list` returns in `device` the one that this means.
- `x` and `y` are points of the upright screen from the top left. `width` and `height` tell how large that is, and a picture is exactly as large. They count only after this session has seen a `screenshot`, an `inspect` or a `read_screen` of that size: otherwise, or after the device was turned, nothing is touched.
- An act is done once and never repeated. The answer comes when the screen stands still, after a few seconds at the latest, and tells whether anything has changed. When the caller goes away, what has not begun is not done, and a finger that is down is lifted.
- The value of a field for a password is never told, by the same rules as in a call. The log has only the name of the action, whether it was done, and how long it took.
- A `launch` also names the simulator for the live picture, as `live` with `isSure`.
- One `era live-helper` for each simulator in use does it, without encoding or sending pictures, one act after another for all sessions. It ends after 2 minutes without a call and with the service, and works beside the one that shows the same simulator in a call. A page of the web tells of its elements only at a point, so there a screenshot is needed.

Ids chosen by a caller are 8 to 64 letters, digits and hyphens. With `session`, `activity` and `inbox` the CLI also sends `pid`, the process that started it: Claude Code. The service remembers it together with the time when it began, because numbers are used again. A plugin older than that is noticed as gone only after 180 s without a command.

`outcome` is `{verdict:"allow"|"deny"|"answer"|"instruct", choiceId?, choiceLabel?, answers?: {question: [text]}, text?, spoken: bool}`. `text` holds the user's own words when they spoke or typed, with the notes of `ApprovalNote`.

`newDetail`: the part of the detail that the chat does not show yet, because the rest arrived as messages. The chat shows only this part; risk, action hash, call and call screen use the whole detail.

Without a paired phone `era plugin request`, `era call` and `era message` fail with an error, and the plugin goes on as if calls were off. `era plugin request` also fails when the session is switched off while the request is being created. For a `permission` the service writes the title from the tool call itself ("Wants to delete build"); `summary` holds only what the action does not say, such as its purpose.

Session names come from `claude agents --json` by session id, then from `name`, then from the folder name.
The service keeps the open requests of a session that went away for 60 s, then cancels them, unless it said goodbye with `endReason` `closed`: then at once. A silent session that still waits for an answer keeps them.
What a session does is kept in memory only. After a restart of the service the plugin says it again, at the latest with the next renewal; a session that does not come back within 60 s is `silent`, and one whose process has ended `closed`.

## 8. Plugin (`plugin/`)

- `/callme on|off|status|here`, per session, kept across reload and resume. Nothing else happens in a session where it is off, except that `/callme` exists.
- When on: the model has the `call_user` tool and knows the rule: call before an action that needs the user, before a decision only the user can make, and to show finished visual work; do not call for progress reports. Attach images by path. `yes` names the action on the yes button. The tool waits and returns the user's answer. An unanswered call means *no approval*.
- `show_live` names the simulator in which the session's app runs, for the live picture in a call. The plugin also notes by itself what the session does with the simulator tools (`attach`, `boot`, `launch`), `simctl boot|install|launch` and `xcodebuild -destination`; what it cannot read for certain it drops.
- `simulator` drives an iOS Simulator through `era plugin simulator` and returns text and the picture. The user is asked once per simulator and session: a `permission` request without `toolName` that names the simulator. The plugin settles which simulator a call means (`simctl list`), writes its UDID into the call, and always sends that UDID.
  - The yes is kept in the state of the plugin by session id and UDID. It survives a reload and ends with `/callme off`, with `/clear` and `/resume`, and with the process. A yes that arrives after that counts for nothing. No, no answer, a cancelled request: no yes. From the first question on, neither a mode nor a rule lets `simulator` use that simulator without one; that it was asked about is kept with the conversation and outlasts all of this. Claude is told not to use, read or photograph it in any other way. As long as the app's tool has not worked for a simulator, every failure of it counts as a no there.
  - When the simulator tool of the desktop app asks (`classic.PermissionRequest`) and the user says yes on the phone, that tool is still denied, with words that send Claude to `simulator` for this device; asked again, the same at once. Allowed at the Mac, it runs as usual. The plugin never answers the card of the app. A call that does not tell which simulator it means is denied at once with the list of them, and nobody is asked.
  - A service that does not know the command: the app's tool is handled like any other, and `simulator` says that the service is too old.
- `classic.PermissionRequest` covers permissions, AskUserQuestion and ExitPlanMode. The local dialog stays usable; a local answer sends `cancel` with `resolvedLocally`. Exception: in the terminal the dialog of a subagent opens only once its request on the phone is closed; `/callme here` or any typed message does that.
- A message typed during a call takes the answer's place in the terminal. The desktop app delivers it only after the call, so there the user stops Claude first and then types; the status line says so.
- A finished turn whose last message asks something becomes a `stopped` request. The answer is delivered with `$.prompt.submit({text, asUser: true})`. Any local prompt cancels it, and so does a turn that Claude starts by itself; if that turn asks nothing new, the question comes back as a new request, at most three times in all. The third request stays open while Claude goes on, until it is answered or a local prompt, a chat message, a call or a new stopped request takes its place; its answer always names the question. The question and its count survive a reload of the plugin. A question whose call already expired in the same turn does not ring again. An API error or a usage limit (`classic.StopFailure`) becomes a system message in the chat (`era plugin message` with `isNote`), with the time it goes on when Claude Code names one for today. It asks nothing, and an open question stays open. From an older plugin it still arrives as a `stopped` request that asks nothing; that one is shown as text without buttons.
- When the last lines hold no plain question, a small model (`$.model.complete`, sonnet) is asked whether the work stands still until the user does something, which is also when the desktop app shows "needs your input". Its question becomes the prompt of the `stopped` request. No usable reply within 15 s means no request. Claude never wrote that question, so every answer to it names it. While Claude goes on by itself, the same question or one more of the model's rings three times at most.
- A window that no other hook covers (the form or sign-in of an MCP server through `classic.Elicitation`, or `session.state` `waiting` on anything but `dialog open`) becomes a `call` request after 2 s, or 2 s after the last dialog that is on the phone has ended. It only asks the user to look at the Mac: no answer fills or closes the window. It is taken back when the window closes.
- When a `Bash` or MCP call that was allowed on the phone has not begun 2 s later (`tool.run`) and the session still waits, Claude Code or the desktop app wants that answer on the Mac. The phone then rings with a `call` request that names the tool and the device and has two `choices`: look at the Mac, or go on without it. One request for each card. The first leaves the card open. The second, a no or an instruction ends the call with a denial that carries the user's words, and what ran beneath is stopped. No answer from the phone grants what the card asks. The request is taken back (`resolvedLocally`) when the card is answered at the Mac. The same call of an MCP tool is not asked on the phone again in this session: this request comes at once. Tools of the desktop app that open a card while they run (`CARD_TOOLS` in `cards.ts`) get it after 2 s, and the app's simulator tool after 25 s (`attach`, `launch`: 70 s), worded as a guess and only until it has worked for that simulator. Until the card is closed the activity is `waitingAtMac` with `permission`.
- Chat from the phone arrives through `inbox` and is submitted the same way. While a call or dialog waits, the message is the answer (`instruct`, never an approval) to the one its `requestId` names or, without one, to the only one that waits. With several waiting it approves nothing. Text written while Claude works says that it approves nothing asked later.
- A message without `requestId` that starts with `[Said on the phone]` answers nothing that waits: a call or a dialog goes on, and an open `stopped` question comes back after the turn. If that question came up during the call, the user has not heard it, and the message says so.
- The notes in square brackets (section 5) are explained to Claude beside each message or answer that has them. What `[Read out on the phone and approved by the user: “…”]` quotes is approved, and Claude is told not to ask for it again. What `[Not approved: “…” …]` quotes is not, and Claude is told not to do it.
- A permission to `Read` a file `~/.era/inbox/<uuid>.jpg` is given at once while calls are on, without a request: the user has just sent that picture. Nothing else is allowed this way.
- Claude's answers go where the user last wrote or decided. After a chat message, an answer in a call or a tap on the phone, everything Claude writes in the main conversation is sent to the chat with `era plugin message` while it is written (`turn.step`), one bubble per paragraph, until a prompt is typed on the Mac. Tables, code blocks and what stands under a heading or a colon stay whole; a list is cut between two items after 600 characters and a paragraph after a sentence beyond 800; after the first bubble, paragraphs shorter than 200 characters share one. A tool call sends what was written before it. When a turn ends with a question, its last paragraph comes with the question's request instead. Claude is told beside such a prompt (`classic.UserPromptSubmit`), or after the next tool call when the user decided something on the phone, that it is read there.
- At the end of a session one command says goodbye and takes back all its requests (`session` with `endReason` `closed`); there is no time for a second. A reload of the plugin is no goodbye.
- While the service starts again, the plugin repeats a request for about 16 s, unless it was settled on the Mac meanwhile.
- If the service is missing or not running, the plugin says so once and leaves Claude Code's normal behaviour untouched. It approves nothing by itself except reading those pictures.

## 9. iPhone app (`ios/`)

SwiftUI, iOS 17+, English and Turkish, bundle id and team as in `ios/Config/Local.xcconfig`. Looks and texts: [DESIGN.md](DESIGN.md). Three tabs: chats (one per session), calls (kept on the phone only), settings; list and chat side by side in a wide window. A request is a message with buttons, a decision is the user's own bubble. CallKit with `localizedCallerName`, video call when there are images; a call to a session is an outgoing CallKit call, also from the Recents of iOS (`INStartCallIntent`). Audio runs only between CallKit's `didActivate` and `didDeactivate`. Speech uses AVSpeechSynthesizer rendered through the same AVAudioEngine as the microphone with voice processing, so echo is cancelled.
