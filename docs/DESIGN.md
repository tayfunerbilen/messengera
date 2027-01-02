# iPhone app: design

Goal: everybody who uses WhatsApp or Telegram can use this app without reading anything. Every Claude session is a **contact**, every request is a **message**, and every decision is an **answer** to that message.

The app speaks English and Turkish and follows the language of the iPhone. This file quotes the English texts.

## Rules

1. There is one thing to do on the screen at a time. A button says what it does: "Yes, send it", "No".
2. System components and the system font are used. Only the bubbles, the waveforms, the call screen and the mascot are drawn by hand. Dynamic Type, VoiceOver, dark mode, Increase Contrast, Reduce Transparency and Reduce Motion are supported. A touch target is at least 44 pt.
3. Words that never appear on the screen: relay, service, session, request, decision, risk. Instead: Mac, chat, question, answer.
4. **Nothing that is not needed.** Hints, footnotes, notices such as "sent successfully" and the same information a second time are forbidden.
5. **What people are used to wins.** Things work as they do in WhatsApp, Telegram, Messages and Phone. Whatever a gesture does can also be done with a button or from a menu.
6. A problem is shown where it is, in one short sentence. Nothing is told by colour alone: there is always a symbol or a word beside it.

## Look

Calm and light: the content runs to the edge of the screen, and the controls are pieces of glass that float above it. There are no bars and no separator lines; the content blurs softly at the top and at the bottom. Before iOS 26 the same pieces are plain cards, and so they are when Reduce Transparency is on.

| | Light | Dark |
| --- | --- | --- |
| Accent | `0866FF` | `6AAEFF` |
| Small accent text | `0550D0` | `6AAEFF` |
| Background | `F4F6FA` | `0C0E12` |
| Incoming bubble and card | `FFFFFF` | `23262C` |
| Outgoing bubble | `DCEAFF` | `173F75` |
| Read tick | `0866FF` | `7CC7FF` |
| Time and secondary text | `58616E` | `B4BCC8` |

- Blue is only for what can be tapped, what is unread, what is the user's own and the mascot. Green is for answering a call and for online, red for hanging up, deleting and what could not be sent.
- Text has a contrast of at least 4.5:1 to its background, symbols and ticks at least 3:1. The accent colour is not enough for small text on the background; `AccentText` is used there.
- Bubbles have a thin border, which becomes clearer with Increase Contrast.
- Symbols are outlines of the same weight. Filled ones are only buttons with a single job, such as play and close, and the error mark.

The colours are in `ios/Messengera/Resources/Assets.xcassets`; sizes, fonts and animations are in `ios/Messengera/Views/Shared/Theme.swift`. They are defined nowhere else, except for the colours of the mascot, which are those of the app icon.

## Mascot

The bubble of the app icon is alive: its three bars are two eyes and a nose, a voice, and the dots of somebody who is writing. It stands for Claude and for the app, never for a chat, whose picture belongs to the user.

- It shows what is really going on, and its mood says the same as the words beside it: ringing, talking with the voice that is heard, listening, writing (the three dots, only while an answer is being written), working (it reads line by line), happy when a call has ended well, sad when the Mac cannot be reached. Without news it looks around and blinks.
- It is on the call screen, below the last message while Claude writes or works, on empty screens and when the Mac is paired. It is not in lists, where many would move at once, and not on buttons.
- With Reduce Motion it holds still in a pose of its mood. VoiceOver reads the words beside it.
- The moods are in `ios/Shared/MascotPose.swift`, the drawing in `ios/Shared/MascotDrawing.swift`. At rest it is the icon that `ios/Tools/make-icon.swift` draws.

## Tabs

- **Chats:** the list of contacts, and search. A large picture, a bold name, two lines of preview; all rows have the same height. When Claude is working, the second line says so. From eight chats on, filters appear at the top: All, Unread, Online. Pinned chats come first, then the latest activity. A waiting question puts an orange question mark on the picture, and while Claude works a ring turns at the corner where the dot for online is. Swiping a row offers read, pin, archive, delete and mute. Archived chats stand behind one row above the first chat; its number is orange when one of them waits for the user. The badge of the tab counts the unread chats.
- **Calls:** like Recents on the iPhone. A tap on a row calls, the "i" beside it opens the info of the chat, and the button at the top right opens "New call".
- **Settings:** the Mac, how much of the limits is used, the voice, how Claude talks (the name of the user and one of four styles, each with an example), the switch "Add new chats automatically", and only those permissions that are missing. "Remove Mac" is on the page of the Mac.

## Chat

At the top, the picture, the name and the status stand in one piece of glass on the left, and the phone button on the right; the messages pass below them. The pinned message floats right under them. At the bottom, plus, the message field, camera and microphone are separate pieces; while there is text the camera withdraws and send takes the place of the microphone. While scrolling, the name of the day that is being read appears at the top, and it disappears when the scrolling stops. Away from the end, the down button appears with the number of new messages. Holding a message opens its menu, swiping it to the right replies to it.

**Info** opens with a tap on the name: a large picture (a tap changes it), the name, project and status below it, and the round buttons Call and Find. Find looks through the messages of this chat, and a tap on a result goes to that message. Below are cards: how the project stands in git; the files of the project; the model and the effort; "Media and files" and the pinned messages with their numbers; notifications and calls; pinning the chat and deleting it. A chat that runs in the background on the Mac also has its permissions there, and "Open in Claude on your Mac".

**Project files** is a folder tree on a page of its own: folders first, a tap opens one in its place, and a folder that holds nothing but another stands with it in one row. The search finds files by name and folder. A file opens on the next page: code in its colours, where no line breaks: a long one is followed to the side, and the line numbers stay at the left; Markdown to be read, with a button for its source; a picture, with a tap for the whole screen; a PDF, a sound or a film as the system shows it. Files that hold passwords or keys stay on the Mac, and the page says so. Nothing can be changed there.

**The status** says only what is known. The three dots appear only while an answer is being written, and the new bubble takes their place. While Claude is working, one line below the last message says what it does. Until the connection stands and the Mac has told everything again it says "connecting…", and a status without news ends by itself.

**What goes on in the background** has a list of its own below the last message, with the time each task has taken. After a turn it is open and has the mascot, because nothing else says why the ring still turns. While Claude works it is a single closed line without a mascot, below the steps. A tap on a task opens the sheet of the steps, which follows for as long as it is open. At its top is the mascot, in the mood of the task, with the name below it and whether it runs, is done, has failed or was cut off, and for how long. Of a workflow only the helpers at work are listed, each with what it does right now; how many are done or were cut off is a folded line below. A tap on a helper opens its page: its last words, its newest steps, and folded what it was asked to do. Of a command the page shows the output, and the command folded.

**Ticks:** a clock, the message is still on the phone; one tick, it has left the phone; two ticks, it is on the Mac; two blue ticks, Claude has read it. Below a waiting message stands what it waits for. When Claude is in a long step, "Read it now" asks for confirmation and then interrupts that step. A message that could not be sent says why, and offers "Send again" only when that would help.

**A question** is an ordinary incoming bubble with its buttons right below. Yes and no stand side by side, options one below the other; several questions are ticked like a poll and go out with a single "Send". Once it is answered the buttons disappear and the answer becomes the user's own bubble on the right. To say something else, the user writes in the message field.

**The files that Claude sends** stand in one bubble: photos and videos at the top, then sounds, then documents, and the text at the bottom. Each kind has its own name: photo, video, audio recording, file.

- **A video** stands in the grid with a play symbol and its length, opens in the same full screen as the photos and starts at once. While it plays, the controls withdraw after three seconds; they come back with a tap or when it stops. The controls are our own, because those of the system bring a second close button. It has sound in silent mode too, and it stops when the user goes to another page, closes it or gets a call. When the phone is turned on its side, photo and video turn as well; after closing, the chat is upright again.
- **A sound** plays like a voice message, with the name of the file above it. It goes on when the phone is locked or another app is opened, and it can be paused from the lock screen; a voice message stops. It has a speed of its own that begins at 1x, because a speed chosen for speech spoils music.
- **A document** has a row with a symbol, name, kind and size; a tap opens the preview of the system. A Markdown file opens in a reading view of our own, because the system shows only its marks: headings, lists, tables that fit the screen, and code with its colours. A long one has a menu with its headings. Pictures in it are shown as their words and never fetched. The step "Read" or "Write" of such a file looks the same.
- While a file is loading, a spinner stands in the place of the symbol. A tap on a file that did not load tries again; one that has expired is pale and says "Expired".
- Saving and sharing are in the menu that opens on hold, and for photos and videos also in full screen: "Save to Photos", "Save to Files".

**Something dangerous:** the bubble says what will happen, shows the whole command and "This can't be undone." The "Approve" button carries the symbol of Face ID or Touch ID, has red text and does not stand out; it asks for confirmation. In other questions long details are shortened, and "Read more" opens them.

## Call screen

It follows the call screen of the iPhone and is always dark, blue at the top and almost black at the bottom, whatever colour the chat has: duration, name, the mascot, and at the bottom Speaker, Message, Mute and a red End. The voice does the work. The question comes to the screen only when there are options, when the voice did not help or when the Mac asks for an answer on the screen. Photos fill the screen as in a video call.

What Claude builds can be there live. The voice opens and closes it, in the same call, and the button does the same without a word. Silence is normal while somebody looks: no "Anything else?", and 10 minutes instead of the usual wait before the call ends. The spoken answer stays short ("Opening it.", "Okay, I turned it off."). When it cannot be shown, one sentence says why.

**While Claude works** nobody should have to wonder whether their words arrived. A line above the buttons says it with the turning ring of the chat list: "Got it. I'll start after this step.", "Working on what you asked for", "Done", and below it what is being done right now. In a live picture without buttons only the step remains, small, where a phone has nothing but its bar. The voice says less than the screen: what Claude found or begins, in its own words, and never just to fill a silence.

"Message" opens the chat without interrupting the call, and the green "Return to call" bar at the top leads back. When a call cannot be connected, "Cancel" and "Call again" remain.

A tap on a notification or on "Message" always leads to the chat itself; a page that was open above it closes.

## Widgets

One ground, the mascot, one colour. A widget is read in a second, and anybody who holds the phone can read it: it names a chat, whether it waits and for how long it has been at work, never what the work is.

- **Small:** how much of a limit is left, a thin bar, and when it begins anew. Holding the widget offers the other limit and the other accounts.
- **Medium:** the same at the left, at the right up to three chats: first those that wait for the user, then those at work, whose time runs on by itself. A tap on a chat opens it, a tap elsewhere the page "Usage".
- **Lock screen:** a ring with what is left, or how many chats are at work and how many wait. No names there.
- The mascot holds still: iOS does not let a widget move.
- iOS decides how often a widget is brought up to date, so it may be some minutes behind. It never shows a limit past its end, and work without news for 90 minutes is no longer shown.
- **While Claude works for long:** one dark card on the lock screen with the mascot, the chat, one line and the time, which counts by itself. In the Dynamic Island the mascot and the time, or the orange question mark of the app when Claude waits. It comes after three minutes and goes when the work is over. Nobody has to begin or close it, and it never makes a sound.

## iPhone Duo

The layout goes by the width of the window, not by the name of the device. When it is closed, the time, the back button and the tabs are in the strip at the side; the top pieces of the chat do not move into that strip. A narrow window has one column; a wide one has the list on the left and the chat, info or settings page on the right. Opening and closing the phone keeps the chat, the text that was typed and the running call. When it is half open, nothing is placed on the fold.
