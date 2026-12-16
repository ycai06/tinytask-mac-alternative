// MacroTap — a tiny mouse & keyboard macro recorder/player for macOS.
// Record everything you do, then replay it at any speed, any number of times.

import Cocoa
import Carbon.HIToolbox
import UniformTypeIdentifiers

// MARK: - Model

func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

struct MacroEvent: Codable {
    var t: Double      // seconds since recording start
    var k: UInt32      // CGEventType raw value
    var d: Data        // serialized CGEvent
}

struct MacroFile: Codable {
    var app = "MacroTap"
    var version = 1
    var events: [MacroEvent]
}

let macroUTType = UTType(exportedAs: "com.local.macrotap.macro", conformingTo: .json)

// MARK: - Recorder

private func recorderCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<Recorder>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}

final class Recorder {
    static let types: [CGEventType] = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        .scrollWheel, .keyDown, .keyUp, .flagsChanged,
    ]
    static let mouseTypes: Set<UInt32> = Set(types.filter {
        $0 != .keyDown && $0 != .keyUp && $0 != .flagsChanged
    }.map(\.rawValue))

    private(set) var events: [MacroEvent] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var startNs: UInt64 = 0
    /// Area (in CG global coordinates, top-left origin) whose mouse events are ignored — our own window.
    var excludeRect: CGRect = .null
    var isRecording: Bool { tap != nil }

    func start() -> Bool {
        var mask: CGEventMask = 0
        for t in Recorder.types { mask |= CGEventMask(1) << CGEventMask(t.rawValue) }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: recorderCallback, userInfo: ref) else { return false }
        events = []
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        startNs = nowNs()
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        trim()
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard Recorder.shouldRecord(type, event, excluding: excludeRect),
              let data = event.data as Data? else { return }
        events.append(MacroEvent(t: Double(nowNs() - startNs) / 1e9, k: type.rawValue, d: data))
    }

    static func shouldRecord(_ type: CGEventType, _ event: CGEvent, excluding rect: CGRect) -> Bool {
        // Never record our own hotkeys (⌃⌥⌘ + key).
        if type == .keyDown || type == .keyUp {
            let f = event.flags
            if f.contains(.maskControl) && f.contains(.maskAlternate) && f.contains(.maskCommand) { return false }
        }
        // Never record clicks on our own window (e.g. the Stop button).
        if mouseTypes.contains(type.rawValue) && rect.contains(event.location) { return false }
        return true
    }

    private func trim() { events = Recorder.trimmed(events) }

    /// Drop the modifier presses that belong to the start/stop hotkey chord, and start the macro at t=0.
    static func trimmed(_ input: [MacroEvent]) -> [MacroEvent] {
        var events = input
        let flags = CGEventType.flagsChanged.rawValue
        while let f = events.first, f.k == flags { events.removeFirst() }
        while let l = events.last, l.k == flags { events.removeLast() }
        if let t0 = events.first?.t {
            events = events.map { var e = $0; e.t -= t0; return e }
        }
        return events
    }
}

// MARK: - Player

final class Player {
    private let lock = NSLock()
    private var stopFlag = false
    private(set) var isPlaying = false

    private var shouldStop: Bool { lock.lock(); defer { lock.unlock() }; return stopFlag }
    func stop() { lock.lock(); stopFlag = true; lock.unlock() }

    /// repeats == 0 means loop forever.
    func play(_ events: [MacroEvent], speed: Double, repeats: Int,
              onPass: @escaping (Int) -> Void, done: @escaping () -> Void) {
        lock.lock(); stopFlag = false; lock.unlock()
        isPlaying = true
        let decoded: [(Double, CGEvent)] = events.compactMap { e in
            CGEvent(withDataAllocator: nil, data: e.d as CFData).map { (e.t, $0) }
        }
        let thread = Thread { [self] in
            let src = CGEventSource(stateID: .hidSystemState)
            src?.localEventsSuppressionInterval = 0
            // Wait (up to 3 s) for the user to let go of the hotkey's modifiers,
            // otherwise ⌃⌥⌘ would be mixed into the first replayed clicks/keys.
            let held: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
            let waitUntil = nowNs() + 3_000_000_000
            while !CGEventSource.flagsState(.hidSystemState).intersection(held).isEmpty && nowNs() < waitUntil {
                if shouldStop { break }
                usleep(10_000)
            }
            var pass = 0
            outer: while repeats == 0 || pass < repeats {
                pass += 1
                let p = pass
                DispatchQueue.main.async { onPass(p) }
                let base = nowNs()
                for (t, ev) in decoded {
                    let target = base + UInt64(max(0, t / speed) * 1e9)
                    while true {
                        if shouldStop { break outer }
                        let n = nowNs()
                        if n >= target { break }
                        usleep(useconds_t(min((target - n) / 1000, 20_000)))
                    }
                    Player.synthesize(from: ev, source: src)?.post(tap: .cghidEventTap)
                }
                usleep(30_000) // tiny breather between loops
            }
            // Make sure no modifier is left "held down".
            if let reset = CGEvent(source: nil) {
                reset.type = .flagsChanged
                reset.flags = []
                reset.post(tap: .cghidEventTap)
            }
            DispatchQueue.main.async {
                self.isPlaying = false
                done()
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Build a brand-new event (fresh timestamp, no stale window/target info) from a recorded one.
    static func synthesize(from o: CGEvent, source src: CGEventSource?) -> CGEvent? {
        let type = o.type
        var e: CGEvent?
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let key = CGKeyCode(o.getIntegerValueField(.keyboardEventKeycode))
            e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: type != .keyUp)
            if type == .flagsChanged { e?.type = .flagsChanged }
            e?.setIntegerValueField(.keyboardEventAutorepeat, value: o.getIntegerValueField(.keyboardEventAutorepeat))
        case .scrollWheel:
            let continuous = o.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let a1 = o.getIntegerValueField(continuous ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
            let a2 = o.getIntegerValueField(continuous ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
            e = CGEvent(scrollWheelEvent2Source: src, units: continuous ? .pixel : .line,
                        wheelCount: 2, wheel1: Int32(a1), wheel2: Int32(a2), wheel3: 0)
            for f: CGEventField in [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                                    .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                                    .scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase,
                                    .scrollWheelEventMomentumPhase] {
                e?.setIntegerValueField(f, value: o.getIntegerValueField(f))
            }
            for f: CGEventField in [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
                e?.setDoubleValueField(f, value: o.getDoubleValueField(f))
            }
            e?.location = o.location
        default: // mouse move / down / up / drag
            let btn = CGMouseButton(rawValue: UInt32(o.getIntegerValueField(.mouseEventButtonNumber))) ?? .left
            e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: o.location, mouseButton: btn)
            e?.setIntegerValueField(.mouseEventClickState, value: o.getIntegerValueField(.mouseEventClickState))
            e?.setIntegerValueField(.mouseEventButtonNumber, value: o.getIntegerValueField(.mouseEventButtonNumber))
        }
        // Keep only real modifier bits from the recording.
        let mods: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand,
                                  .maskAlphaShift, .maskSecondaryFn, .maskNumericPad]
        e?.flags = o.flags.intersection(mods)
        return e
    }
}

// MARK: - Global hotkeys (Carbon — no permission needed)

final class HotKeys {
    static var handler: ((UInt32) -> Void)?
    private var refs: [EventHotKeyRef?] = []

    static let recordID: UInt32 = 1
    static let playID: UInt32 = 2

    func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let hk = id.id
            DispatchQueue.main.async { HotKeys.handler?(hk) }
            return noErr
        }, 1, &spec, nil, nil)
        register(kVK_ANSI_R, id: HotKeys.recordID)
        register(kVK_ANSI_P, id: HotKeys.playID)
    }

    private func register(_ key: Int, id: UInt32) {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(cmdKey | optionKey | controlKey),
                            EventHotKeyID(signature: 0x4D43_5450 /* MCTP */, id: id),
                            GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let recorder = Recorder()
    let player = Player()
    let hotKeys = HotKeys()

    var panel: NSPanel!
    var recordButton: NSButton!
    var playButton: NSButton!
    var openButton: NSButton!
    var saveButton: NSButton!
    var optionsButton: NSButton!
    var statusLabel: NSTextField!
    var statusTimer: Timer?

    var events: [MacroEvent] = []
    var fileURL: URL?
    var dirty = false
    var currentPass = 0

    let defaults = UserDefaults.standard
    var speed: Double {
        get { let v = defaults.double(forKey: "speed"); return v > 0 ? v : 1 }
        set { defaults.set(newValue, forKey: "speed") }
    }
    /// 0 = continuous
    var repeats: Int {
        get { defaults.object(forKey: "repeats") == nil ? 1 : defaults.integer(forKey: "repeats") }
        set { defaults.set(newValue, forKey: "repeats") }
    }
    var hideWhilePlaying: Bool {
        get { defaults.bool(forKey: "hideWhilePlaying") }
        set { defaults.set(newValue, forKey: "hideWhilePlaying") }
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        buildPanel()
        hotKeys.install()
        HotKeys.handler = { [weak self] id in
            if id == HotKeys.recordID { self?.toggleRecord(nil) }
            if id == HotKeys.playID { self?.togglePlay(nil) }
        }
        // No permission prompt at launch — we only ask when Record/Play actually needs it.
        // A light poll keeps the status line in sync once the user flips the switch in Settings.
        lastTrusted = AXIsProcessTrusted()
        Log.write("launch \(Bundle.main.bundlePath) accessibility=\(lastTrusted) listen=\(CGPreflightListenEventAccess())")
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = AXIsProcessTrusted()
            if t != self.lastTrusted {
                self.lastTrusted = t
                Log.write("accessibility changed → \(t)")
                self.refreshUI()
            }
        }
        refreshUI()
        NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--uitest") { UITest.run(self) }
        if let i = CommandLine.arguments.firstIndex(of: "--screenshot"), i + 1 < CommandLine.arguments.count {
            renderScreenshot(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        if CommandLine.arguments.contains("--ask-permissions") && !lastTrusted {
            Log.write("requesting permissions (launch option)")
            requestPermissions()
        }
    }

    var lastTrusted = false

    /// Renders the main window (with a sample macro loaded) to a PNG, for the README. Then quits.
    func renderScreenshot(to url: URL) {
        events = (0..<1532).map { MacroEvent(t: Double($0) * 12.4 / 1531, k: 5, d: Data()) }
        lastTrusted = true
        refreshUI()
        statusLabel.stringValue = "12.4s · 1532 events · speed 1× · repeat ∞"
        panel.title = "Fill form"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let frame = self.panel.contentView?.superview,
                  let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { exit(1) }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            do {
                try rep.representation(using: .png, properties: [:])!.write(to: url)
                print("wrote \(url.path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
                exit(0)
            } catch { print(error); exit(1) }
        }
    }

    /// Ask macOS for the permissions (adds MacroTap to the lists in System Settings) and explain what to do.
    func requestPermissions() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        _ = CGRequestListenEventAccess()
    }

    // Don't use "terminate after last window closed": AppKit doesn't count our floating
    // panel as a window, so closing the Save/Open dialog would quit the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === panel {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === panel else { return true }
        guard confirmDiscard() else { return false }
        dirty = false // already asked; don't ask again on terminate
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        player.stop()
        recorder.stop()
        return confirmDiscard() ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first, confirmDiscard() { load(url) }
    }

    // MARK: UI construction

    func makeButton(_ title: String, _ symbol: String, _ action: Selector, _ tip: String) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title)!
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))!
        let b = NSButton(title: title, image: img, target: self, action: action)
        b.imagePosition = .imageAbove
        b.isBordered = false
        b.font = .systemFont(ofSize: 11)
        b.toolTip = tip
        b.widthAnchor.constraint(equalToConstant: 58).isActive = true
        b.heightAnchor.constraint(equalToConstant: 46).isActive = true
        return b
    }

    func buildPanel() {
        openButton = makeButton("Open", "folder", #selector(openDocument(_:)), "Open a macro (⌘O)")
        saveButton = makeButton("Save", "square.and.arrow.down", #selector(saveDocument(_:)), "Save the macro (⌘S)")
        recordButton = makeButton("Record", "record.circle", #selector(toggleRecord(_:)), "Record / stop (⌃⌥⌘R)")
        playButton = makeButton("Play", "play.fill", #selector(togglePlay(_:)), "Play / stop (⌃⌥⌘P)")
        optionsButton = makeButton("Options", "gearshape", #selector(showOptions(_:)), "Speed, repeat and more")

        let row = NSStackView(views: [openButton, saveButton, recordButton, playButton, optionsButton])
        row.spacing = 2

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail

        let col = NSStackView(views: [row, statusLabel])
        col.orientation = .vertical
        col.spacing = 4
        col.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        statusLabel.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true

        panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .utilityWindow],
                        backing: .buffered, defer: false)
        panel.contentView = col
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.setFrameAutosaveName("MacroTapPanel")
        if !panel.setFrameUsingName("MacroTapPanel") { panel.center() }
        panel.makeKeyAndOrderFront(nil)
    }

    func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About MacroTap", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Open Accessibility Settings…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide MacroTap", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit MacroTap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New", action: #selector(newDocument(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Save", action: #selector(saveDocument(_:)), keyEquivalent: "s")
        let saveAs = fileMenu.addItem(withTitle: "Save As…", action: #selector(saveDocumentAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let macroItem = NSMenuItem(); main.addItem(macroItem)
        let macroMenu = NSMenu(title: "Macro")
        let rec = macroMenu.addItem(withTitle: "Record / Stop", action: #selector(toggleRecord(_:)), keyEquivalent: "r")
        rec.keyEquivalentModifierMask = [.control, .option, .command]
        let play = macroMenu.addItem(withTitle: "Play / Stop", action: #selector(togglePlay(_:)), keyEquivalent: "p")
        play.keyEquivalentModifierMask = [.control, .option, .command]
        macroItem.submenu = macroMenu

        let winItem = NSMenuItem(); main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = winMenu
        NSApp.windowsMenu = winMenu

        NSApp.mainMenu = main
    }

    // MARK: Options menu

    @objc func showOptions(_ sender: NSButton) {
        let menu = NSMenu()

        let speedItem = menu.addItem(withTitle: "Playback Speed", action: nil, keyEquivalent: "")
        let speedMenu = NSMenu()
        for s in [0.25, 0.5, 1, 2, 4, 10, 100] {
            let it = speedMenu.addItem(withTitle: s == 100 ? "100× (as fast as possible)" : "\(fmt(s))×",
                                       action: #selector(setSpeed(_:)), keyEquivalent: "")
            it.representedObject = s
            it.state = abs(s - speed) < 0.0001 ? .on : .off
        }
        speedItem.submenu = speedMenu

        let repItem = menu.addItem(withTitle: "Repeat", action: nil, keyEquivalent: "")
        let repMenu = NSMenu()
        let presets = [1, 2, 3, 5, 10, 25, 100]
        for n in presets {
            let it = repMenu.addItem(withTitle: n == 1 ? "Once" : "\(n) times", action: #selector(setRepeat(_:)), keyEquivalent: "")
            it.tag = n
            it.state = repeats == n ? .on : .off
        }
        repMenu.addItem(.separator())
        let cont = repMenu.addItem(withTitle: "Continuous (until stopped)", action: #selector(setRepeat(_:)), keyEquivalent: "")
        cont.tag = 0
        cont.state = repeats == 0 ? .on : .off
        let custom = repMenu.addItem(withTitle: presets.contains(repeats) || repeats == 0 ? "Custom…" : "Custom (\(repeats) times)…",
                                     action: #selector(setCustomRepeat(_:)), keyEquivalent: "")
        custom.state = presets.contains(repeats) || repeats == 0 ? .off : .on
        repItem.submenu = repMenu

        menu.addItem(.separator())
        let hide = menu.addItem(withTitle: "Hide Window While Playing", action: #selector(toggleHide(_:)), keyEquivalent: "")
        hide.state = hideWhilePlaying ? .on : .off

        menu.addItem(.separator())
        menu.addItem(withTitle: "Hotkeys:  ⌃⌥⌘R record/stop   ⌃⌥⌘P play/stop", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(withTitle: "Open Accessibility Settings…", action: #selector(openAccessibilitySettings), keyEquivalent: "")

        for it in menu.items + speedMenu.items + repMenu.items where it.action != nil { it.target = self }
        menu.autoenablesItems = false
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc func setSpeed(_ item: NSMenuItem) { speed = item.representedObject as? Double ?? 1; refreshUI() }
    @objc func setRepeat(_ item: NSMenuItem) { repeats = item.tag; refreshUI() }
    @objc func toggleHide(_ item: NSMenuItem) { hideWhilePlaying.toggle() }

    @objc func setCustomRepeat(_ item: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = "Repeat how many times?"
        alert.informativeText = "Enter 0 to repeat until stopped."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = "\(repeats)"
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn, let n = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), n >= 0 {
            repeats = n
            refreshUI()
        }
    }

    @objc func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: Record / Play

    var cgPanelRect: CGRect {
        let f = panel.frame
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
    }

    @objc func toggleRecord(_ sender: Any?) {
        if player.isPlaying { return }
        if recorder.isRecording {
            recorder.stop()
            statusTimer?.invalidate()
            events = recorder.events
            dirty = !events.isEmpty
            refreshUI()
            return
        }
        guard confirmDiscard() else { return }
        recorder.excludeRect = panel.isVisible ? cgPanelRect : .null
        if !recorder.start() {
            Log.write("record: event tap creation failed (accessibility=\(AXIsProcessTrusted()) listen=\(CGPreflightListenEventAccess()))")
            requestPermissions()
            permissionAlert()
            return
        }
        Log.write("record: started")
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refreshUI() }
        refreshUI()
    }

    @objc func togglePlay(_ sender: Any?) {
        if recorder.isRecording { return }
        if player.isPlaying { player.stop(); return }
        guard !events.isEmpty else { NSSound.beep(); return }
        if !AXIsProcessTrusted() {
            Log.write("play: not trusted for accessibility")
            requestPermissions()
            permissionAlert()
            return
        }
        Log.write("play: \(events.count) events, speed \(speed), repeats \(repeats)")
        let wasVisible = panel.isVisible
        if hideWhilePlaying { panel.orderOut(nil) }
        currentPass = 0
        player.play(events, speed: speed, repeats: repeats,
                    onPass: { [weak self] p in self?.currentPass = p; self?.refreshUI() },
                    done: { [weak self] in
                        guard let self else { return }
                        if self.hideWhilePlaying && wasVisible { self.panel.orderFront(nil) }
                        self.refreshUI()
                    })
        refreshUI()
    }

    func permissionAlert() {
        let alert = NSAlert()
        alert.messageText = "MacroTap needs permission to see and control input"
        alert.informativeText = """
        Open System Settings → Privacy & Security and turn MacroTap on under both \
        "Accessibility" and "Input Monitoring". Then try again (you may need to quit and reopen MacroTap).
        """
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { openAccessibilitySettings() }
    }

    // MARK: Status

    func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }

    var macroDuration: Double { events.last?.t ?? 0 }

    func refreshUI() {
        let recording = recorder.isRecording
        let playing = player.isPlaying

        recordButton.image = NSImage(systemSymbolName: recording ? "stop.circle.fill" : "record.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        recordButton.contentTintColor = recording ? .systemRed : nil
        recordButton.title = recording ? "Stop" : "Record"

        playButton.image = NSImage(systemSymbolName: playing ? "stop.fill" : "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        playButton.contentTintColor = playing ? .systemGreen : nil
        playButton.title = playing ? "Stop" : "Play"

        recordButton.isEnabled = !playing
        playButton.isEnabled = !recording && (playing || !events.isEmpty)
        openButton.isEnabled = !recording && !playing
        saveButton.isEnabled = !recording && !playing && !events.isEmpty
        optionsButton.isEnabled = !recording

        let rep = repeats == 0 ? "∞" : "\(repeats)×"
        let settings = "speed \(fmt(speed))× · repeat \(rep)"
        statusLabel.textColor = .secondaryLabelColor
        if !lastTrusted && !recording && !playing {
            statusLabel.stringValue = "⚠︎ Needs Accessibility permission — Options ▸ Open Accessibility Settings"
            statusLabel.textColor = .systemOrange
        } else if recording {
            statusLabel.stringValue = "● Recording… \(recorder.events.count) events · ⌃⌥⌘R to stop"
        } else if playing {
            let of = repeats == 0 ? "" : "/\(repeats)"
            statusLabel.stringValue = "▶ Playing pass \(currentPass)\(of) · ⌃⌥⌘P to stop"
        } else if events.isEmpty {
            statusLabel.stringValue = "No macro · \(settings)"
        } else {
            statusLabel.stringValue = String(format: "%.1fs · %d events · ", macroDuration, events.count) + settings
        }

        let name = fileURL?.deletingPathExtension().lastPathComponent ?? (events.isEmpty ? "MacroTap" : "Untitled")
        panel.title = name + (dirty ? " — Edited" : "")
        panel.isDocumentEdited = dirty
        panel.representedURL = fileURL
    }

    // MARK: Documents

    /// Returns false if the user cancelled.
    func confirmDiscard() -> Bool {
        guard dirty, !events.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the current macro?"
        alert.informativeText = "Your recording will be lost if you don't save it."
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(as: fileURL == nil)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    @objc func newDocument(_ sender: Any?) {
        guard !recorder.isRecording, !player.isPlaying, confirmDiscard() else { return }
        events = []; fileURL = nil; dirty = false
        refreshUI()
    }

    @objc func openDocument(_ sender: Any?) {
        guard !recorder.isRecording, !player.isPlaying, confirmDiscard() else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [macroUTType, .json]
        if p.runModal() == .OK, let url = p.url { load(url) }
    }

    func load(_ url: URL) {
        do {
            let file = try JSONDecoder().decode(MacroFile.self, from: Data(contentsOf: url))
            events = file.events
            fileURL = url
            dirty = false
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch {
            NSAlert(error: error).runModal()
        }
        refreshUI()
    }

    @objc func saveDocument(_ sender: Any?) { _ = save(as: fileURL == nil) }
    @objc func saveDocumentAs(_ sender: Any?) { _ = save(as: true) }

    func save(as pick: Bool) -> Bool {
        guard !events.isEmpty else { return true }
        var url = fileURL
        if pick || url == nil {
            let p = NSSavePanel()
            p.allowedContentTypes = [macroUTType]
            p.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".tmacro"
            guard p.runModal() == .OK, let u = p.url else { return false }
            url = u
        }
        guard let url else { return false }
        do {
            try JSONEncoder().encode(MacroFile(events: events)).write(to: url, options: .atomic)
            fileURL = url
            dirty = false
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            refreshUI()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    // Menu validation
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return !events.isEmpty && !recorder.isRecording && !player.isPlaying
        case #selector(openDocument(_:)), #selector(newDocument(_:)):
            return !recorder.isRecording && !player.isPlaying
        case #selector(togglePlay(_:)):
            return !recorder.isRecording && (player.isPlaying || !events.isEmpty)
        case #selector(toggleRecord(_:)):
            return !player.isPlaying
        default:
            return true
        }
    }
}

// MARK: - Log (~/Library/Logs/MacroTap.log)

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/MacroTap.log")
    static func write(_ msg: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.data(using: .utf8)!.write(to: url)
        }
    }
}

// MARK: - Entry point

if CommandLine.arguments.contains("--selftest") { exit(UnitTests.run()) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
