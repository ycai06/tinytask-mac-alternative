// Built-in tests.
//   MacroTap --selftest   logic tests, no UI, no input posted (safe anywhere)
//   MacroTap --uitest     launches the real app and checks window behaviour; if Accessibility
//                         is granted it also records + replays input into its OWN test window.

import Cocoa
import Carbon.HIToolbox

private var failures = 0
private func check(_ ok: Bool, _ name: String) {
    let line = (ok ? "PASS  " : "FAIL  ") + name
    print(line); fflush(stdout)
    Log.write("test " + line)
    if !ok { failures += 1 }
}

// MARK: - Logic tests

enum UnitTests {
    static func roundTrip(_ e: CGEvent) -> CGEvent { CGEvent(withDataAllocator: nil, data: e.data!)! }

    static func run() -> Int32 {
        let src = CGEventSource(stateID: .privateState)

        // Mouse events survive record → serialize → synthesize.
        let mouse: [(CGEventType, CGMouseButton, Int64, Bool)] = [
            (.leftMouseDown, .left, 0, true), (.leftMouseUp, .left, 0, true),
            (.rightMouseDown, .right, 1, true), (.rightMouseUp, .right, 1, true),
            (.otherMouseDown, .center, 2, true), (.leftMouseDragged, .left, 0, false),
            (.mouseMoved, .left, 0, false),
        ]
        for (type, btn, num, clicky) in mouse {
            let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: CGPoint(x: 123.5, y: 456), mouseButton: btn)!
            if clicky { e.setIntegerValueField(.mouseEventClickState, value: 2) }
            e.flags = [.maskShift, .maskNonCoalesced]
            let s = Player.synthesize(from: roundTrip(e), source: nil)
            check(s != nil, "mouse type \(type.rawValue): synthesized")
            guard let s else { continue }
            check(s.type == type, "mouse type \(type.rawValue): type kept")
            check(s.location == CGPoint(x: 123.5, y: 456), "mouse type \(type.rawValue): location kept")
            check(s.getIntegerValueField(.mouseEventButtonNumber) == num, "mouse type \(type.rawValue): button kept")
            if clicky { check(s.getIntegerValueField(.mouseEventClickState) == 2, "mouse type \(type.rawValue): double-click state kept") }
            check(s.flags.contains(.maskShift) && !s.flags.contains(.maskCommand) && !s.flags.contains(.maskNonCoalesced),
                  "mouse type \(type.rawValue): only real modifiers kept")
        }

        // Keys.
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: down)!
            e.flags = [.maskCommand]
            let s = Player.synthesize(from: roundTrip(e), source: nil)!
            check(s.type == (down ? .keyDown : .keyUp), "key \(down ? "down" : "up"): type kept")
            check(s.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_A), "key \(down ? "down" : "up"): keycode kept")
            check(s.flags.contains(.maskCommand) && !s.flags.contains(.maskShift), "key \(down ? "down" : "up"): modifiers kept")
        }
        let fc = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Shift), keyDown: true)!
        fc.type = .flagsChanged
        fc.flags = [.maskShift]
        let sfc = Player.synthesize(from: roundTrip(fc), source: nil)!
        check(sfc.type == .flagsChanged && sfc.flags.contains(.maskShift)
              && sfc.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Shift), "modifier change kept")

        // Scrolling (mouse wheel lines and trackpad pixels).
        let line = CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: -3, wheel2: 1, wheel3: 0)!
        let sl = Player.synthesize(from: roundTrip(line), source: nil)!
        check(sl.type == .scrollWheel && sl.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3
              && sl.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 1, "line scroll kept")
        let px = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: -40, wheel2: 7, wheel3: 0)!
        let sp = Player.synthesize(from: roundTrip(px), source: nil)!
        check(sp.getIntegerValueField(.scrollWheelEventIsContinuous) == 1
              && sp.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -40
              && sp.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 7, "pixel scroll kept")

        // Hotkey / own-window filtering.
        let hot = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_R), keyDown: true)!
        hot.flags = [.maskControl, .maskAlternate, .maskCommand]
        check(!Recorder.shouldRecord(.keyDown, hot, excluding: .null), "hotkey ⌃⌥⌘R not recorded")
        let plain = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_R), keyDown: true)!
        check(Recorder.shouldRecord(.keyDown, plain, excluding: .null), "plain key recorded")
        let rect = CGRect(x: 0, y: 0, width: 50, height: 50)
        let inside = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left)!
        let outside = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 100, y: 10), mouseButton: .left)!
        check(!Recorder.shouldRecord(.leftMouseDown, inside, excluding: rect), "click on own window not recorded")
        check(Recorder.shouldRecord(.leftMouseDown, outside, excluding: rect), "click elsewhere recorded")
        check(Recorder.shouldRecord(.keyDown, plain, excluding: rect), "keys recorded even with exclude rect")

        // Trimming hotkey modifier noise.
        let k = CGEventType.keyDown.rawValue, f = CGEventType.flagsChanged.rawValue
        let raw = [MacroEvent(t: 0.1, k: f, d: Data()), MacroEvent(t: 0.5, k: k, d: Data()),
                   MacroEvent(t: 0.9, k: k, d: Data()), MacroEvent(t: 1.0, k: f, d: Data())]
        let tr = Recorder.trimmed(raw)
        check(tr.count == 2 && abs(tr[0].t) < 1e-9 && abs(tr[1].t - 0.4) < 1e-9, "trim drops leading/trailing modifiers, starts at 0")
        check(Recorder.trimmed([]).isEmpty, "trim of empty recording")

        // Save → load round trip.
        let events = [MacroEvent(t: 0, k: CGEventType.leftMouseDown.rawValue, d: inside.data! as Data),
                      MacroEvent(t: 0.25, k: CGEventType.keyDown.rawValue, d: plain.data! as Data)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("macrotap-test.tmacro")
        do {
            try JSONEncoder().encode(MacroFile(events: events)).write(to: url, options: .atomic)
            let back = try JSONDecoder().decode(MacroFile.self, from: Data(contentsOf: url))
            check(back.events.count == 2 && back.events[1].t == 0.25 && back.events[0].d == events[0].d, "save/load round trip")
            let ev = CGEvent(withDataAllocator: nil, data: back.events[0].d as CFData)
            check(ev?.type == .leftMouseDown && ev?.location == CGPoint(x: 10, y: 10), "loaded event decodes")
        } catch {
            check(false, "save/load round trip: \(error)")
        }
        try? FileManager.default.removeItem(at: url)

        print(failures == 0 ? "ALL LOGIC TESTS PASSED" : "\(failures) LOGIC TEST(S) FAILED")
        return failures == 0 ? 0 : 1
    }
}

// MARK: - App tests

final class ClickCounter: NSObject {
    var n = 0
    @objc func hit(_ sender: Any?) { n += 1 }
}

enum UITest {
    static func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

    static func finish() {
        print(failures == 0 ? "ALL APP TESTS PASSED" : "\(failures) APP TEST(S) FAILED")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    static func run(_ d: AppDelegate) {
        after(0.6) {
            check(d.panel.isVisible, "main window shown at launch")
            check(!d.player.isPlaying && !d.recorder.isRecording, "idle at launch")

            // Regression: closing another window (like the Save dialog) must not quit the app.
            let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 80),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.makeKeyAndOrderFront(nil)
            w.close()
            after(0.8) {
                check(d.panel.isVisible, "app survives another window closing")

                let save = NSSavePanel()
                save.begin { _ in }
                after(1.0) {
                    save.cancel(nil)
                    after(1.0) {
                        check(d.panel.isVisible, "app survives Save dialog closing")
                        check(d.applicationShouldTerminateAfterLastWindowClosed(NSApp) == false, "no quit-on-last-window")
                        playbackTest(d)
                    }
                }
            }
        }
    }

    /// Records real input and replays it, entirely inside MacroTap's own test window.
    static func playbackTest(_ d: AppDelegate) {
        let trusted = AXIsProcessTrusted()
        print("INFO  accessibility=\(trusted) inputMonitoring=\(CGPreflightListenEventAccess())")
        guard trusted else {
            print("SKIP  record/playback test — Accessibility not granted to this build")
            finish(); return
        }

        let counter = ClickCounter()
        let tw = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 150),
                          styleMask: [.titled], backing: .buffered, defer: false)
        tw.title = "MacroTap self-test"
        tw.level = .floating
        tw.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 20, y: 100, width: 300, height: 24))
        let button = NSButton(title: "Click target", target: counter, action: #selector(ClickCounter.hit(_:)))
        button.frame = NSRect(x: 20, y: 20, width: 300, height: 60)
        tw.contentView?.addSubview(field)
        tw.contentView?.addSubview(button)
        tw.center()
        NSApp.activate(ignoringOtherApps: true)
        tw.makeKeyAndOrderFront(nil)

        let h = NSScreen.screens.first!.frame.height
        func cg(_ v: NSView) -> CGPoint {
            let r = tw.convertToScreen(v.convert(v.bounds, to: nil))
            return CGPoint(x: r.midX, y: h - r.midY)
        }
        let src = CGEventSource(stateID: .hidSystemState)
        func click(_ p: CGPoint) {
            for t in [CGEventType.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!
                e.setIntegerValueField(.mouseEventClickState, value: 1)
                e.post(tap: .cghidEventTap)
            }
        }
        func type(_ key: Int) {
            for down in [true, false] {
                CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(key), keyDown: down)!.post(tap: .cghidEventTap)
            }
        }

        // Click the text field (focuses the window even if another app was in front).
        // Give the window server time to show the window first, and retry a few times.
        func focus(_ tries: Int, then go: @escaping () -> Void) {
            if NSApp.isActive && tw.isKeyWindow { go(); return }
            guard tries > 0 else {
                check(false, "could focus the test window (another app kept focus) — not sending keystrokes")
                finish(); return
            }
            NSApp.activate(ignoringOtherApps: true)
            tw.makeKeyAndOrderFront(nil)
            click(cg(field))
            after(0.6) { focus(tries - 1, then: go) }
        }
        after(0.6) { focus(5) {
            tw.makeFirstResponder(field)
            field.stringValue = ""

            d.recorder.excludeRect = .null
            check(d.recorder.start(), "recording starts (event tap created)")
            after(0.2) {
                click(cg(button))
                after(0.3) {
                    tw.makeFirstResponder(field)
                    type(kVK_ANSI_B)
                    after(0.5) {
                        d.recorder.stop()
                        let ev = d.recorder.events
                        let kinds = Set(ev.map(\.k))
                        check(kinds.contains(CGEventType.leftMouseDown.rawValue) && kinds.contains(CGEventType.leftMouseUp.rawValue),
                              "recording captured the click (\(ev.count) events)")
                        check(kinds.contains(CGEventType.keyDown.rawValue), "recording captured the keystroke")
                        check(counter.n == 1 && field.stringValue == "b", "live input reached the test window")

                        // Replay twice at 2× speed into a clean window.
                        counter.n = 0
                        field.stringValue = ""
                        tw.makeFirstResponder(field)
                        guard NSApp.isActive, tw.isKeyWindow else {
                            check(false, "test window still focused before playback"); finish(); return
                        }
                        let started = nowNs()
                        d.player.play(ev, speed: 2, repeats: 2, onPass: { _ in }, done: {
                            let secs = Double(nowNs() - started) / 1e9
                            check(counter.n == 2, "playback clicked the button twice (got \(counter.n))")
                            check(field.stringValue == "bb", "playback typed twice (got \"\(field.stringValue)\")")
                            check(secs < 5, String(format: "playback finished promptly (%.2fs)", secs))
                            check(CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
                                  "no modifiers stuck after playback")

                            // Stop works mid-loop.
                            d.player.play(ev, speed: 0.25, repeats: 0, onPass: { _ in }, done: {
                                check(!d.player.isPlaying, "continuous playback stops on request")
                                tw.close()
                                finish()
                            })
                            after(0.3) { d.player.stop() }
                        })
                    }
                }
            }
        } }
    }
}
