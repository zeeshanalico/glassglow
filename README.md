# Glass Chat

A small native macOS app that shows chatgpt.com in a see-through glass window.
It uses your normal ChatGPT account in an embedded web view; no API key.

Requires macOS 26 and the Xcode command line tools.

## Build

```bash
./build.sh
```

This produces `Glass Chat.app` next to the script. Copy it to `/Applications`.

## Features

- Clear or blurred window background, with Background Opacity and Blur sliders (View menu)
- Zen mode: sidebar, top bar and disclaimer hidden; View > Show Sidebar (Cmd+Shift+S) brings the sidebar back
- Control+Option+Space shows or hides the window from any app
- Listen: records the sound the Mac is playing, stops on silence, when you speak, or by hand
  (Control+Option+R), transcribes it on-device and puts the text in the chat input

## Layout

- `Sources/main.swift` – window, menus, hotkeys, web view
- `Sources/Glass.swift` – the script injected into ChatGPT's page to make it transparent
- `Sources/Listen.swift` – system-audio recording, auto-stop and transcription
- `make_icon.swift` – draws the app icon

The glass script and the chat-input insertion depend on ChatGPT's page structure
and may need adjusting when the site changes.
