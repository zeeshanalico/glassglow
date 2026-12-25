# Glassglow

A small native macOS app that shows ChatGPT in a see-through glass window.
It uses your normal ChatGPT account in an embedded web view: no API key and no
extra subscription.

**[Download and install guide](https://zeeshanalico.github.io/glassglow/)**

Glassglow is an independent project. It is not affiliated with, endorsed by or
sponsored by OpenAI or Google; ChatGPT is a trademark of OpenAI and Google is a
trademark of Google LLC. The app only displays chatgpt.com and google.com, and
you sign in there yourself.

- Clear or blurred window, with adjustable background opacity and blur
- Zen mode: only the conversation and the input box, filling the whole window
- Works in a small window; text starts at 75% size
- Listen: records the sound your Mac is playing, transcribes it on the Mac and
  puts the text in the chat input
- Control+Option+Space shows or hides the window from any app
- ChatGPT or Google's AI Mode in the same window: switch with the arrows button in the title bar or Cmd+Shift+G
- Open at Login (in the Glassglow menu), so the shortcut is always ready
- Tells you when ChatGPT or Google has changed under it, and when a newer Glassglow is out
- Hide from Screen Sharing (Window menu): the window is left out of screenshots,
  recordings and screen sharing while you still see it

## Requirements

- A Mac with Apple silicon running macOS 26 or later
- To build from source: the Xcode command line tools (`xcode-select --install`)

## Install

### Option 1: download the app

1. Download [Glassglow.zip](https://github.com/zeeshanalico/glassglow/releases/latest/download/Glassglow.zip).
2. Unzip it and drag **Glassglow** into your Applications folder.
3. The app is not notarised by Apple, so the first launch needs one extra step:
   right-click the app, choose **Open**, then **Open** again. If macOS still
   refuses, run this once:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Glassglow.app"
   ```

### Option 2: build it yourself

```bash
git clone https://github.com/zeeshanalico/glassglow.git
```

```bash
cd glassglow && ./build.sh
```

```bash
cp -R "Glassglow.app" /Applications/
```

`build.sh` compiles the Swift sources, draws the icon and signs the app for
local use. It produces `Glassglow.app` next to the script.

This branch transcribes Live Assist with Whisper, so the first build also
fetches and builds [whisper.cpp](https://github.com/ggml-org/whisper.cpp) into
`third_party/` (about a minute and a half). That needs CMake:

```bash
brew install cmake
```

### Keeping permissions across builds

The script signs the app for local use only, and macOS treats every such build
as a new app: it asks again for audio, microphone and screen permission. If
you have a code-signing certificate in your keychain (one you make yourself in
Keychain Access is enough for your own Mac), name it and the permissions stay:

```bash
GLASS_SIGN_IDENTITY="Your Certificate Name" ./build.sh
```

## First run

1. Open **Glassglow** from Applications.
2. Sign in to ChatGPT in the window. Google, Apple and Microsoft sign-in open in
   a normal solid window and close themselves when done.
3. The first time you use Listen, macOS asks for permission:
   - **Screen & System Audio Recording** – to record the sound the Mac plays
   - **Microphone** – only used to notice that you started speaking
   - **Speech Recognition** – to turn the recording into text on the Mac

   You can change these later in System Settings › Privacy & Security.

Rebuilding the app from source resets these permissions, because each local
build is signed afresh; macOS will simply ask again. Until you answer the
prompt, the record button stays on "Starting…".

## Using it

The six buttons at the top right of the window:

| Button | What it does | Shortcut |
| --- | --- | --- |
| Arrows | Switches between ChatGPT and Google's AI Mode | Cmd+Shift+G |
| Sidebar | Shows or hides ChatGPT's sidebar | Cmd+Shift+S |
| Half circle | Background opacity and blur sliders | – |
| Aa | Text colour: ChatGPT's own, white, black, or white with a dark outline (each click moves to the next) | – |
| Leaf | Zen mode on or off | Ctrl+Cmd+Z |
| Record | Starts recording; press again to stop and add the text to the chat. While it is transcribing, pressing it cancels | Ctrl+Option+R |

**Speak a prompt from anywhere: Ctrl+Option+D.** The first press brings Glassglow forward and starts the page's own dictation (the microphone in the input box). Press it again to finish and send what you said. It is also in the Listen menu as *Dictate, Then Send*.

**When ChatGPT or Google changes.** Both sites change without notice, and a change
can break the glass styling or zen mode. A few seconds after a chat page loads,
Glassglow checks that the pieces it depends on are still there (the input box, the
microphone button, the zen layout, its own styling). If one is missing twice in a
row it says so once ("ChatGPT seems to have changed…"), adds a line to the Glassglow
menu that copies diagnostics, and looks for an update. It catches missing pieces,
not every visual change.

**Updates.** Once a day Glassglow asks GitHub for the latest release, and offers it
when it is newer than the one you have: Download opens the release page in your
browser. Nothing is downloaded or installed by the app itself, and nothing about
you is sent. *Check for Updates…* and the *Check for Updates Automatically* switch
are in the Glassglow menu.

**Motion.** Switching zen mode, switching between ChatGPT and Google, starting a
new chat and showing or hiding the window with the shortcut all fade rather than
jump; status messages fade in and out; the record button pulses while it records.
With *Reduce motion* on in System Settings, all of it is instant.

**Moving the window.** Drag it by the top bar, in zen mode too. In a narrow
window the buttons fill the bar, so they are handles as well: press a button and
move to drag the window; press and release in place to click it.

**Hide from Screen Sharing (Best Effort): Shift+Cmd+H** (Window menu). With it on,
Glassglow asks macOS to leave its windows out of screenshots, screen recordings
and screen sharing; viewers see whatever is behind it. Every window is covered:
the main one, the opacity popover, menus, and the icons' tooltips are switched
off. It is off until you turn it on and stays on across restarts.

It is *best effort* because Apple offers no guaranteed way to stay out of a
capture, and reports differ between Macs and capture tools. On the Mac it was
built on (macOS 26) still screenshots and a live ScreenCaptureKit stream both left
the window out; a menu can show for a few hundredths of a second as it opens.
Zoom, Teams, Meet and QuickTime were not tested, so try it in your own meeting
app, watched from a second device, before relying on it. The Dock icon and the
app's name in the menu bar still show in a full-screen share.

To test a live stream yourself (the terminal needs Screen Recording permission):

```bash
swiftc -O tools/sharetest.swift -o /tmp/sharetest && /tmp/sharetest
```

**Hide Window While Screen Is Captured** (Window menu, off by default). This one
does not depend on the capturing app: when macOS shows its recording indicator,
Glassglow takes its window off the screen, and puts it back a few seconds after
the capture ends. Bring it back yourself at any time with Control+Option+Space.
Two limits. The indicator is identical for the microphone and for a capture
(measured: same windows, same place, alone or together), so while a microphone
is in use, which is most calls, only Zoom's own sharing helper is recognised; in
Meet or Teams with your microphone on the window does not hide by itself. And
the window is on screen for about two seconds after a capture starts.

### Live Assist

Live Assist listens to the sound your Mac is playing, such as the other person
on a call, and puts their questions to ChatGPT or Google from the account you
are signed in to. It needs no API key. It is for conversations where everyone
knows a tool is helping: practice interviews, your own meetings, lectures.

1. Choose **Assist → Notes for Live Assist…** and write about yourself (your
   background and experience) and about the conversation (the role, the
   company, the agenda). This is optional.
2. Press Control+Option+A, or the ear button in the title bar. The status line
   shows the words as they are heard.
3. When a question has been heard the status line shows it. Press
   Control+Option+Return to send it. The answer appears in the chat.

Turn on **Assist → Answer Questions Automatically** to send each question
without pressing anything. It is off to begin with.

**Answer Length** (short, medium, detailed) and **Answer Style** (key points
to expand on, or the exact words to say) under the Assist menu change the
instruction the assistant is given. A change takes effect with the next
question.

**Ask About the Screen** (Control+Option+S) sends a picture of the display
your pointer is on, without Glassglow in it, and asks for the answer to what
it shows: a coding problem, a slide, a diagram. It works with or without Live
Assist running. macOS asks once for permission to record the screen.

**Include What I Say** also transcribes your microphone, on your Mac, and
passes what you said along with the next question, so the assistant does not
repeat your own answer back to you. Your words never trigger an answer. It is
off to begin with. With speakers the microphone hears the other person too;
words that match what was just heard from the Mac are left out.

**Copy Transcript** and **Save Transcript…** give you what was heard in the
session, one line per stretch of speech with the time and who spoke. It is
kept in memory until Live Assist is next started, and is written to disk only
when you save it.

How it decides what a question is: it waits for the speaker to pause (about a
second after something shaped like a question, longer after anything else).
A sentence that ends in a question mark, starts with a word like what, how, can
or explain, or contains "tell me about" or "walk me through" counts as a
question. Statements are kept for a minute and sent along with the next
question as background. Small talk ("can you hear me?") is ignored. The same
question is not sent twice. Control+Option+Return always sends whatever has
been heard, question or not.

Transcription is done by a Whisper model (small, quantised) running on your
Mac. The first time Live Assist starts it downloads the model, 190 MB, into
`~/Library/Application Support/Glassglow/models`. Turn off **Assist →
Transcribe with Whisper** to use macOS's own speech recognition instead, which
needs no download and almost no memory.

Measured on a MacBook Air M1 with 8 GB, on one spoken sample: with Whisper a
question was picked up 1.0 to 1.5 seconds after the speaker stopped, with
macOS's recogniser about 2 seconds. Whisper added about 250 MB to the app's
memory while listening, and took 12 seconds to load the very first time and
under a second after that. Neither has been measured on a real call.

Things to know:

- Speech is turned into text on your Mac. Only the question's text goes to
  ChatGPT or Google, as a message from you.
- Only the Mac's sound is heard unless you turn on **Include What I Say**.
  Anything else the Mac plays (a video, music with words) is transcribed too.
- A picture of your screen goes to ChatGPT or Google as an attachment from
  your account, with everything visible on that display. Close what you
  would not want uploaded first.
- After the question is sent, the answer takes as long as the site takes.
- If you are typing in the box yourself, a question is not sent over your text.
- The first question of a session carries your notes and a short instruction
  on how to answer, so it is a longer message.
- Sending messages automatically is against OpenAI's terms for ChatGPT's
  website, and a free account has a message limit. The shortcut sends one
  message per press.
- While Live Assist is on, **Hide Window While Screen Is Captured** still
  hides the window for a Zoom screen share, which it recognises by Zoom's
  sharing helper. It cannot tell any other app's share from Glassglow's own
  listening, so for those it does not hide the window.
- In many places recording or transcribing a conversation needs the consent of
  everyone in it. Tell the people you are talking to.

### All shortcuts

| From any app | |
| --- | --- |
| Show or hide Glassglow | Control+Option+Space |
| Start or stop recording the Mac's sound | Control+Option+R |
| Dictate, press again to send | Control+Option+D |
| Start or stop Live Assist | Control+Option+A |
| Send the question just heard | Control+Option+Return |
| Ask about what is on the screen | Control+Option+S |

| Inside the window | |
| --- | --- |
| Zen mode | Control+Cmd+Z |
| Show or hide the sidebar | Shift+Cmd+S |
| Switch between ChatGPT and Google | Shift+Cmd+G |
| Hide from Screen Sharing | Shift+Cmd+H |
| New chat | Cmd+N |
| Reload | Cmd+R |
| Back, forward | Cmd+[ , Cmd+] |
| Larger, smaller, normal text | Cmd+plus, Cmd+minus, Cmd+0 |
| Discard the recording | Control+Option+Delete |

If another app already uses one of the three global shortcuts, Glassglow says
so at launch.

Everything is also in the menu bar:

- **View** – Background Opacity, Blur, Glass Style, sidebar, Text Colour, Zen Mode, New Chat
  (Cmd+N), Reload, text size (Cmd+plus, Cmd+minus, Cmd+0)
- **Listen** – Start Recording, Discard Recording, and three switches:
  - *Record Automatically When Sound Plays*
  - *Stop When I Speak*
  - *Send Automatically*
- **Window** – Show or Hide Glassglow, Hide from Screen Sharing (Best Effort), Hide Window While Screen Is Captured

While recording, the words are typed into the input box as they are heard and
corrected as the transcriber settles on them. Anything already in the box stays
in front. Status messages ("Starting…", "Recording 0:05") appear in a small
pill under the title bar.

Pressing record shows "Starting…" for a moment while macOS sets up the audio
capture; the recording begins when the pill changes to "Recording".

A recording stops on its own after 3 seconds of silence, when you start
speaking (if that switch is on), after 10 minutes, or when you press the record
button. If nothing audible plays for 12 seconds it stops and says so.

The Background Opacity and Blur sliders shape the main chat area only. The
sidebar, the input box, menus and dialogs keep a fixed light blur of their own,
so they stay readable even with the main area fully clear.

In zen mode the conversation gets as much room as possible: the row of icons
under each reply is hidden, and the input box becomes a single borderless strip
across the bottom of the window, edge to edge, with only the dictate button. Press Return to
send. Leave zen mode to get the add, model and voice buttons back.

No single text colour is readable over every background. **White with Dark
Outline** comes closest, because the dark edge separates the letters from
whatever is behind the window; raising Blur or Background Opacity helps too.

With *Record Automatically* on, sound made by ChatGPT itself (read aloud, voice)
does not start a recording.

Signed out, zen mode leaves ChatGPT's top bar visible so the **Log in** button
can be reached.

## Tests

The page styling is covered by Playwright tests that run the app's real page
script in WebKit against stand-in ChatGPT and Google pages (they never contact
chatgpt.com or google.com).

```bash
cd tests && npm install && npm run setup
```

```bash
cd tests && npm test
```

They check the clear backgrounds, message bubbles, input box, opacity slider,
zen mode, text colour and the sidebar toggle in signed-in, signed-out and wide layouts,
Google's AI Mode, the dictate shortcut, sending a Live Assist question, and a set of `regressions:` groups with one
test per bug that was fixed, so a failure names what came back. The native parts
(title-bar buttons, blur, recording, dragging, hiding from screen sharing) are not
covered by them.

The rule that decides when Live Assist answers has its own check:

```bash
swiftc -parse-as-library -o /tmp/gatetest tools/gatetest.swift Sources/QuestionGate.swift && /tmp/gatetest
```

Run the Playwright tests with the display awake and unlocked: the mouse tests stall while the
screen is asleep.

## Troubleshooting

If something looks wrong (zen mode not applying, a missing cursor), choose
**View → Copy Diagnostics** while it is happening and paste the result into a
bug report. It copies the app version and the page's layout state; it contains
the address of the open chat but none of its text.

- **A part of the page turned solid or dark.** ChatGPT changes its page often.
  Press Cmd+R to reload; if it stays, the page script in `Sources/Glass.swift`
  needs adjusting.
- **Recording says no sound was heard.** Allow Glassglow under System Settings ›
  Privacy & Security › Screen & System Audio Recording, then try again.
- **The text was copied instead of typed.** The input box could not be found;
  paste with Cmd+V.
- **The window is empty.** Check the internet connection; the app retries on
  its own, or press Cmd+R.

## Project layout

- `Sources/main.swift` – start-up, and which sites count as the assistant's own pages
- `Sources/AppDelegate.swift` – window, title-bar buttons, glass and blur, cursor, panels
- `Sources/Menu.swift` – menus, their actions, the ChatGPT/Google switch, hotkeys
- `Sources/Navigation.swift` – page loads, popups, downloads, page dialogs
- `Sources/ListenBridge.swift` – typing a recording's words into the input box
- `Sources/Debug.swift` – development checks (only run when asked for by environment variable)
- `Sources/Glass.swift` – the script injected into ChatGPT's page
- `Sources/Listen.swift` – system-audio recording, auto-stop and transcription
- `Sources/Assist.swift` – Live Assist: hearing a call and sending its questions
- `Sources/QuestionGate.swift` – the rule for when a question has been asked
- `Sources/MicStream.swift` – Live Assist: transcribing what you say yourself
- `Sources/ScreenAsk.swift` – sending a picture of the screen with a question
- `Sources/WhisperTranscriber.swift` – Whisper transcription for Live Assist
- `tools/build-whisper.sh` – fetches and builds whisper.cpp
- `make_icon.swift` – draws the app icon
- `tests/` – Playwright tests for the page script

## Notes

- This is an unofficial wrapper around the chatgpt.com and google.com websites
  and is not affiliated with OpenAI or Google.
- The adjustable blur uses a private macOS window call, so it could stop
  working in a future macOS version; the Frosted and Liquid Glass styles do not
  depend on it.
