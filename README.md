# MacroTap — a TinyTask alternative for Mac

**Looking for TinyTask on macOS?** TinyTask is Windows-only. MacroTap is a free, open-source macro recorder for Mac that works the same simple way: press **Record**, do something, press **Stop**, then hit **Play** to replay your mouse clicks and keystrokes — at any speed, as many times as you like.

![MacroTap window](docs/screenshot.png)

One small floating window, five buttons, no account, no setup. Use it as a mouse recorder, keyboard recorder, or auto clicker to automate repetitive tasks on your Mac.

**[⬇ Download MacroTap for Mac](../../releases/latest)** — free, ~350 KB, Apple silicon + Intel, macOS 13+

> MacroTap is an independent project. It is not affiliated with or endorsed by TinyTask or its developers.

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
git clone https://github.com/ycai06/tinytask-mac-alternative.git
cd tinytask-mac-alternative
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

## FAQ

**Is there a TinyTask for Mac?**
TinyTask itself only runs on Windows. MacroTap is a Mac app built around the same idea — a tiny record/play macro tool — and adds speed control, repeat counts, and global hotkeys.

**Can I use it as an auto clicker on Mac?**
Yes. Record the clicks you want, set **Options → Repeat → Continuous**, and press Play. Press `⌃⌥⌘P` to stop.

**Does it record keyboard input too?**
Yes — keystrokes, modifier keys (⇧ ⌃ ⌥ ⌘), mouse moves, clicks, double-clicks, right-clicks, drags and scrolling.

**Can I speed up or slow down a macro?**
Yes, from 0.25× to 100× in **Options → Playback Speed**.

**Why does macOS ask for Accessibility and Input Monitoring?**
Any Mac app that records or replays input needs these. MacroTap uses them only locally and makes no network connections.

**Does it open TinyTask `.rec` files?**
Not yet — macros are saved as `.tmacro` files.

## Privacy

Everything stays on your Mac. MacroTap makes no network connections. Recorded macros contain exactly what you typed while recording — **don't record passwords**, and be careful sharing `.tmacro` files.

## License

[MIT](LICENSE)
