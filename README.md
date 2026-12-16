# MacroTap

A tiny mouse & keyboard macro recorder for macOS. Press record, do something, press stop — then replay it at any speed, as many times as you like.

Inspired by the simplicity of TinyTask on Windows: one small window, five buttons, no setup.

## Features

- **Record** mouse moves, clicks, drags, scrolling, key presses and modifier keys, with exact timing
- **Play back** at 0.25× – 100× speed
- **Repeat** once, N times, or continuously until stopped
- **Global hotkeys** that work from any app
  - `⌃⌥⌘R` — start / stop recording
  - `⌃⌥⌘P` — start / stop playback
- **Save / open** macros as `.tmacro` files
- Optional: hide the window while a macro plays
- Small floating window that stays on top; native Swift/AppKit, universal binary (Apple silicon + Intel)

## Install

### Download

1. Grab `MacroTap.zip` from the [latest release](../../releases/latest) and unzip it.
2. Move `MacroTap.app` to `/Applications`.
3. The app isn't notarized by Apple, so the first time you open it macOS will block it. Either right-click the app → **Open** → **Open**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/MacroTap.app
   ```

### Build from source

Requires Xcode command-line tools (Swift 5.9+), macOS 13 or later.

```bash
git clone https://github.com/ycai06/macrotap.git
cd macrotap
./build.sh --install   # builds build/MacroTap.app and copies it to /Applications
```

## Permissions

MacroTap needs two macOS permissions to see and replay input:

- **Accessibility** — to play back clicks and keystrokes
- **Input Monitoring** — to record them

The first time you press Record or Play, macOS will ask. Turn MacroTap on in **System Settings → Privacy & Security**, under both lists. If something isn't working, the status line in the window tells you which permission is missing, and `~/Library/Logs/MacroTap.log` has details.

> Building from source: the build signs the app ad-hoc with a designated requirement pinned to its bundle ID, so the permission you grant survives rebuilds.

## Tests

```bash
# Logic tests (no UI, no input sent)
./build/MacroTap.app/Contents/MacOS/MacroTap --selftest

# End-to-end: launches the app, records a click + keystroke into its own test window,
# replays them and checks they arrived. Needs Accessibility; briefly moves the mouse.
open -W -n --stdout /tmp/macrotap-uitest.txt /Applications/MacroTap.app --args --uitest
cat /tmp/macrotap-uitest.txt
```

## How it works

- Recording uses a listen-only `CGEventTap`; each event is stored with its timestamp.
- Playback rebuilds every event fresh (`CGEvent` mouse/keyboard/scroll constructors) and posts it to the HID event stream on a background thread, so timestamps and window targeting are always current.
- Hotkeys use Carbon `RegisterEventHotKey`, which needs no permission. Hotkey keystrokes, and clicks on MacroTap's own window, are never recorded.

## Privacy

Everything stays on your Mac. MacroTap makes no network connections. Recorded macros contain exactly what you typed while recording — **don't record passwords**, and be careful sharing `.tmacro` files.

## License

[MIT](LICENSE)
