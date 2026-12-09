#if TEXY_PERF
import AppKit
import QuartzCore
import TexyCore

/// Performance scenarios for docs/perf.md, compiled only into the build made by
/// `scripts/measure-perf.sh` (`TEXY_PERF` compilation condition); never part of a shipping build.
///
/// `TEXY_PERF` (environment) picks the scenario; each prints `perf <key>=<value>` lines and exits:
/// - `restore`: the session in `TEXY_SUPPORT_DIR` restores; first frame and the time until the
///   previously active tab is in front with its text drawn (both from process start).
/// - `open:<path>`: opens the file after the first frame; time from the open call until its text is
///   drawn, then RSS after the text has settled.
/// - `type:<path>:<count>`: opens the file, puts the caret at its end and sends `count` key-down
///   events (one every 50 ms, through `NSApp.sendEvent`, so the whole key path runs). `key_*`: per
///   keystroke, from sending it to the end of that run-loop pass, after Core Animation committed the
///   frame showing it (event handling, deferred blocks such as the status bar, layout and drawing).
///   `key_cpu_*`: the main thread's CPU time over the same span, which machine load doesn't inflate.
/// - `scroll:<path>`: opens the file, then scrolls from top to bottom in 600 display frames (a
///   scroller drag, the worst case for TextKit 1's non-contiguous layout), then 300 frames of 40 pt
///   steps (trackpad-like) from the middle; per frame, the scroll, layout and display time.
/// - `snapshot:<path>:<png>`: opens the file and writes the window's content to a PNG.
/// - `hscroll:<path>`: opens the file and scrolls right in 120 steps of 400 pt (long-line check).
/// - `refuse:<path>`: opens the file and reports whether a tab was added (it must not be).
/// - `idle:<seconds>:<png>`: launches (restoring the session in `TEXY_SUPPORT_DIR`), waits, then
///   reports whether the launch page is still in front and writes the window's content to a PNG.
/// - `multitype:<path>:<cursors>:<count>`: opens the file, puts a caret at the start of each of its first
///   `cursors` lines (`MultiCursor.rectangle`, columns 0/0), then sends keys as `type:` does; also prints
///   `multitype_per_key_ms` (median) and `multitype_max_ms`. `multitype:<path>:spread:<count>`: two carets,
///   at the start of the first and of the last line (one storage edit spanning the whole file), the view
///   following the last; `spreadtop`: the same carets, the view following the first.
/// - `multicheck`: multi-cursor editing in an untitled tab (type, undo, delete, word and line deletes,
///   scrolling, paste, copy, marked text and its commit, cancel and unmark, the add commands with whole-word
///   matching, a line command, virtual space past line ends, Esc), through the real key path where it matters; prints `multicheck=ok` or
///   `multicheck=fail:<step>`.
/// `TEXY_PERF_DELAY=<seconds>` waits before the scenario (time to attach `xctrace record --attach`).
/// Every timestamp is taken after Core Animation committed the frame (same observer as startup).
@MainActor
enum PerfHarness {
    private static var wc: MainWindowController!
    private static var documents: DocumentController!

    static func start(windowController: MainWindowController, documents: DocumentController) {
        guard let spec = ProcessInfo.processInfo.environment["TEXY_PERF"], !spec.isEmpty else { return }
        wc = windowController
        self.documents = documents
        report("first_frame_ms", ms(since: StartupMetrics.processStartTime()))
        // TEXY_PERF_DELAY seconds before the scenario starts, so Instruments can attach first.
        let delay = Double(ProcessInfo.processInfo.environment["TEXY_PERF_DELAY"] ?? "") ?? 0
        guard delay <= 0 else {
            report("pid", Double(getpid()))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { run(spec) }
            }
            return
        }
        run(spec)
    }

    private static func run(_ spec: String) {
        let parts = spec.split(separator: ":", maxSplits: 2).map(String.init)
        switch parts[0] {
        case "restore": restore()
        case "open": open(parts[1]) { _ in finish() }
        case "type": open(parts[1]) { tab in type(in: tab, count: Int(parts[safe: 2] ?? "") ?? 200) }
        case "scroll": open(parts[1]) { tab in scroll(tab) }
        case "refuse": refuse(parts[1])
        case "idle": idle(seconds: Double(parts[1]) ?? 5, png: parts[safe: 2])
        case "hscroll": open(parts[1]) { tab in hscroll(tab) }
        case "snapshot": open(parts[1]) { _ in snapshot(to: parts[2]) }
        case "multitype":
            let rest = (parts[safe: 2] ?? "").split(separator: ":").map(String.init)
            open(parts[1]) { tab in multitype(in: tab, cursors: rest[safe: 0] ?? "2", count: Int(rest[safe: 1] ?? "") ?? 100) }
        case "multicheck": multicheck()
        default: fatalError("unknown TEXY_PERF scenario \(spec)")
        }
    }

    // MARK: Scenarios

    private static func restore() {
        let page = wc.tabs.active
        whenFrame({ () -> Bool in
            guard let tab = wc.tabs.active, tab !== page else { return false }
            return textShown(tab)
        }) {
            report("time_to_text_ms", ms(since: StartupMetrics.processStartTime()))
            report("tabs", Double(wc.tabs.tabs.count))
            reportMemory()
            // exit(0) a moment after the switch is a force-quit to the restore-loop marker: clear it,
            // or the next run in the same folder would keep the launch page in front.
            SessionStore(root: AppDelegate.supportDirectory).clearRestoreMarker()
            finish()
        }
    }

    private static func idle(seconds: Double, png: String?) {
        let page = wc.tabs.active
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated {
                report("launch_page_in_front", wc.tabs.active === page ? 1 : 0)
                report("tabs", Double(wc.tabs.tabs.count))
                report("active_text_hidden", Double(wc.tabs.active?.rightToLeftLineLength ?? 0))
                if let png { snapshot(to: png) } else { finish() }
            }
        }
    }

    private static func open(_ path: String, then: @escaping @MainActor (Tab) -> Void) {
        let url = URL(fileURLWithPath: path)
        let t0 = CACurrentMediaTime()
        documents.open(urls: [url])
        whenFrame({ () -> Bool in
            guard let tab = wc.tabs.active, tab.fileURL?.standardizedFileURL == url.standardizedFileURL else { return false }
            return textShown(tab)
        }) {
            let tab = wc.tabs.active!
            report("open_ms", (CACurrentMediaTime() - t0) * 1000)
            report("length_utf16", Double(tab.storage.length))
            report("wrap_forced_off", tab.forceNoWrap ? 1 : 0)
            report("has_horizontal_scroller", tab.view?.scroll.hasHorizontalScroller == true ? 1 : 0)
            report("rtl_line_hidden", Double(tab.rightToLeftLineLength ?? 0))
            // Let background layout and the session's work settle, then read memory.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    reportMemory()
                    then(tab)
                }
            }
        }
    }

    private static func refuse(_ path: String) {
        let before = wc.tabs.tabs.count
        documents.open(urls: [URL(fileURLWithPath: path)])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                report("tab_added", wc.tabs.tabs.count > before ? 1 : 0)
                report("alert_shown", wc.window?.attachedSheet != nil || NSApp.modalWindow != nil ? 1 : 0)
                finish()
            }
        }
    }

    /// Long line, wrap off: 120 frames scrolling right by 400 pt each (the view widens as the visible
    /// part of the line is laid out), then reports the frame times and how far it got.
    private static func hscroll(_ tab: Tab) {
        guard let view = tab.view else { return finish() }
        let clip = view.scroll.contentView
        var samples: [Double] = []
        for _ in 0..<120 {
            let t0 = CACurrentMediaTime()
            let x = min(clip.bounds.origin.x + 400, view.text.frame.width - clip.bounds.width)
            clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
            view.scroll.reflectScrolledClipView(clip)
            view.scroll.window?.displayIfNeeded()
            CATransaction.flush()
            samples.append((CACurrentMediaTime() - t0) * 1000)
        }
        summarize("hscroll_frame", samples)
        report("hscroll_x_pt", clip.bounds.origin.x)
        report("text_width_pt", view.text.frame.width)
        if let png = ProcessInfo.processInfo.environment["TEXY_PERF_SNAPSHOT"] { return snapshot(to: png) }
        finish()
    }

    /// Writes the window's content (gutter, text, status bar) to a PNG, for checking drawing by eye.
    private static func snapshot(to path: String) {
        guard let view = wc.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return finish()
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        finish()
    }

    /// Carets at the starts of the first `cursors` lines (or, for `spread`, of the first and the last
    /// line), then keys as `type:` sends them.
    private static func multitype(in tab: Tab, cursors: String, count: Int) {
        guard let view = tab.view else { return finish() }
        let doc = tab.storage.mutableString
        let set: CaretSet?
        if cursors == "spread" || cursors == "spreadtop" {
            // The primary (which the view follows) is the last caret for `spread`, the first for `spreadtop`.
            let last = doc.lineRange(for: NSRange(location: max(doc.length - 1, 0), length: 0)).location
            set = CaretSet([Caret(0), Caret(last)], primary: cursors == "spread" ? 1 : 0)
        } else {
            var start = 0
            for _ in 1..<max(Int(cursors) ?? 2, 1) { start = doc.lineRange(for: NSRange(location: start, length: 0)).upperBound }
            set = MultiCursor.rectangle(in: doc, anchor: 0, head: start, anchorColumn: 0, headColumn: 0)
        }
        guard let set else { print("multitype: no carets"); return finish() }
        view.text.window?.makeFirstResponder(view.text)
        view.text.setCarets(set)
        view.text.scrollRangeToVisible(set.primaryCaret.range)
        report("multitype_carets", Double(view.text.carets?.carets.count ?? 1))
        report("multitype_multi_mode", view.text.carets != nil ? 1 : 0)
        type(in: tab, count: count, placeCaret: false) { samples in
            let sorted = samples.sorted()
            guard !sorted.isEmpty else { return }
            report("multitype_per_key_ms", sorted[(sorted.count - 1) / 2])
            report("multitype_max_ms", sorted.last!)
            report("multitype_carets_after", Double(view.text.carets?.carets.count ?? 1))
            report("multitype_multi_mode_after", view.text.carets != nil ? 1 : 0)
        }
    }

    private static func type(in tab: Tab, count: Int, placeCaret: Bool = true,
                             done: (@MainActor ([Double]) -> Void)? = nil) {
        guard let view = tab.view, let window = wc.window else { return finish() }
        if placeCaret {
            // TEXY_PERF_CARET=mid types at the end of the middle line instead of at the end of the text.
            var end = tab.storage.length
            if ProcessInfo.processInfo.environment["TEXY_PERF_CARET"] == "mid" {
                let s = tab.storage.mutableString
                end = s.lineRange(for: NSRange(location: end / 2, length: 0)).upperBound - 1
            }
            view.text.setSelectedRange(NSRange(location: end, length: 0))
            view.text.scrollRangeToVisible(NSRange(location: end, length: 0))
        }
        var samples: [Double] = []
        var cpu: [Double] = []
        var sent = 0
        func next() {
            guard sent < count else {
                summarize("key", samples)
                summarize("key_cpu", cpu)
                done?(samples)
                report("length_after", Double(tab.storage.length))
                if let png = ProcessInfo.processInfo.environment["TEXY_PERF_SNAPSHOT"] { return snapshot(to: png) }
                return finish()
            }
            sent += 1
            let chars = sent % 20 == 0 ? "\r" : String(UnicodeScalar(UInt8(97 + sent % 26)))
            let code: UInt16 = chars == "\r" ? 36 : 0
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil,
                                         characters: chars, charactersIgnoringModifiers: chars,
                                         isARepeat: false, keyCode: code)!
            let t0 = CACurrentMediaTime()
            let c0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            NSApp.sendEvent(event)
            whenFrame({ true }) {
                samples.append((CACurrentMediaTime() - t0) * 1000)
                cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c0) / 1_000_000)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { next() } }
            }
        }
        // A moment for the jump to the end to lay out, so the first sample is a keystroke, not the jump.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { next() } }
    }

    /// Multi-cursor editing checks. Each step sets its own text and carets, acts (sub-actions a run-loop
    /// turn apart, so each keystroke is its own event and undo group), then checks text and carets.
    private static func multicheck() {
        let tab = wc.newTab()
        whenFrame({ tab.view != nil }) {
            guard let text = tab.view?.text, let window = wc.window else { return fail("setup") }
            window.makeFirstResponder(text)
            let doc = tab.storage
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("dk.enhance-it.texy.multicheck"))
            text.pasteboardOverride = pasteboard

            func start(_ string: String, carets offsets: [Int]) {
                text.setCarets(nil)
                doc.replaceCharacters(in: NSRange(location: 0, length: doc.length),
                                      with: NSAttributedString(string: string, attributes: text.typingAttributes))
                text.breakUndoCoalescing()
                tab.undoManager.removeAllActions()
                text.setCarets(CaretSet(offsets.map { Caret($0) }, primary: offsets.count - 1))
            }
            func key(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil,
                                             characters: chars, charactersIgnoringModifiers: chars,
                                             isARepeat: false, keyCode: code)!
                NSApp.sendEvent(event)
            }
            func heads() -> [Int]? { text.carets?.carets.map(\.head) }
            // The line index, kept from the replacements of each multi-cursor edit, matches a fresh one.
            @MainActor func indexOK() -> Bool { tab.lines.index == LineIndex(text: doc.mutableString) }
            @MainActor func undoAll() { while tab.undoManager.canUndo { _ = text.tryToPerform(Selector(("undo:")), with: nil) } }
            func mark(_ s: String) {
                text.setMarkedText(s, selectedRange: NSRange(location: (s as NSString).length, length: 0),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
            }

            // A catalog command's menu item, validated and performed as a click on it would be. (Synthetic
            // key events don't do: AppKit matches them to key equivalents ignoring Shift, so ⌘D would hit
            // Duplicate Line's ⌘⇧D. The real keys are checked by hand.)
            @MainActor func command(_ id: CommandID) {
                func find(_ menu: NSMenu) -> (NSMenu, Int)? {
                    for (i, item) in menu.items.enumerated() {
                        if (item.representedObject as? CommandID) == id { return (menu, i) }
                        if let sub = item.submenu, let found = find(sub) { return found }
                    }
                    return nil
                }
                guard let main = NSApp.mainMenu, let (menu, i) = find(main) else { return print("multicheck: no item \(id.rawValue)") }
                menu.update()
                guard menu.items[i].isEnabled else { return print("multicheck: \(id.rawValue) disabled") }
                menu.performActionForItem(at: i)
            }

            let probe = NSTextInsertionIndicator(frame: .zero)
            @MainActor func indicatorsShown() -> Bool {
                text.subviews.allSatisfy { ($0 as? NSTextInsertionIndicator)?.displayMode != .hidden }
            }
            // A plain click (a mouse-up is queued so the click ends at once) before the character at `offset`.
            @MainActor func click(at offset: Int) {
                guard let lm = text.layoutManager, let tc = text.textContainer else { return }
                let r = lm.boundingRect(forGlyphRange: NSRange(location: lm.glyphIndexForCharacter(at: offset), length: 1),
                                        in: tc)
                let o = text.textContainerOrigin
                let p = text.convert(NSPoint(x: r.minX + o.x + 1, y: r.midY + o.y), to: nil)
                @MainActor func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
                text.mouseDown(with: mouse(.leftMouseDown))
            }

            typealias Step = (name: String, actions: [@MainActor () -> Void], check: @MainActor () -> Bool)
            let steps: [Step] = [
                ("type", [{ start("ab\ncd\nef", carets: [0, 3, 6]) }, { key("X", code: 7) }, { key("Y", code: 16) }],
                 { doc.mutableString == "XYab\nXYcd\nXYef" && heads() == [2, 7, 12] && indexOK() }),
                // ⌘Z's menu action, sent up the responder chain from the editor as the menu would (a
                // synthesized ⌘Z key event finds no key window when the app was launched in the background).
                ("undo", [{ start("ab\ncd\nef", carets: [0, 3, 6]) }, { key("X", code: 7) }, { key("Y", code: 16) },
                          { _ = text.tryToPerform(Selector(("undo:")), with: nil) }],
                 { doc.mutableString == "ab\ncd\nef" && text.carets == nil && !tab.undoManager.canUndo && indexOK() }),
                ("undo", [{ key("Z", code: 6) }],
                 { doc.mutableString == "Zab\ncd\nef" && text.carets == nil }),
                ("delete", [{ start("ab\ncd\nef", carets: [1, 4, 7]) }, { key("\u{7F}", code: 51) }],
                 { doc.mutableString == "b\nd\nf" && heads() == [0, 2, 4] && indexOK() }),
                ("paste", [{
                    start("b\nd\nf", carets: [0, 2, 4])
                    pasteboard.clearContents()
                    pasteboard.setString("1\n2\n3", forType: .string)
                }, { text.paste(nil) }],
                 { doc.mutableString == "1b\n2d\n3f" && heads() == [1, 4, 7] && indexOK() }),
                ("marked", [{ start("ab\ncd\nef", carets: [0, 3]) }, {
                    text.setMarkedText("\u{B4}", selectedRange: NSRange(location: 1, length: 0),
                                       replacementRange: NSRange(location: NSNotFound, length: 0))
                }, {
                    text.insertText("\u{E9}", replacementRange: NSRange(location: NSNotFound, length: 0))
                }],
                 { doc.mutableString == "\u{E9}ab\n\u{E9}cd\nef" && heads() == [1, 5] && !text.hasMarkedText() }),
                // Leaving multi-cursor mode mid-composition (Esc, then a selection change): undo goes all
                // the way back to the start text, with no stray marked character.
                ("markedcollapse", [{ start("ab\ncd\nef", carets: [0, 3]) }, { key("X", code: 7) }, { mark("\u{B4}") },
                                    { text.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }, { undoAll() }],
                 { doc.mutableString == "ab\ncd\nef" && text.carets == nil && !text.hasMarkedText() && indexOK() }),
                ("markedcollapse", [{ start("ab\ncd\nef", carets: [2, 5]) }, { key("X", code: 7) }, { mark("\u{B4}") },
                                    { mark("\u{B4}e") }, { text.setSelectedRange(NSRange(location: 0, length: 0)) },
                                    { undoAll() }],
                 { doc.mutableString == "ab\ncd\nef" && text.carets == nil && !text.hasMarkedText() && indexOK() }),
                // ⌘Z while composing: the marked text is undone first, then the earlier steps, back to the start.
                ("markedundo", [{ start("ab\ncd\nef", carets: [0, 3]) }, { key("X", code: 7) }, { mark("\u{B4}") },
                                { _ = text.tryToPerform(Selector(("undo:")), with: nil) }],
                 { doc.mutableString == "Xab\nXcd\nef" && text.carets == nil && !text.hasMarkedText() && indexOK() }),
                ("markedundo", [{ undoAll() }],
                 { doc.mutableString == "ab\ncd\nef" && text.carets == nil && indexOK() }),
                // The Undo menu item, now targeting the editor, is validated and titled by the window.
                ("undomenu", [{ start("ab\ncd\nef", carets: [0, 3]) }, { key("X", code: 7) }],
                 {
                     let undoItem = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
                     let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
                     let ok = text.validateMenuItem(undoItem) && undoItem.title == "Undo Typing"
                         && !text.validateMenuItem(redoItem)
                     if !ok { print("multicheck undomenu: \(undoItem.title) \(text.validateMenuItem(undoItem)) \(text.validateMenuItem(redoItem))") }
                     return ok
                 }),
                // ⌘D twice from a caret in "foo": the word, then its next match; typing replaces both.
                ("nextmatch", [{ start("foo bar foo", carets: [1]) },
                               { command(.cursorAddNextMatch) }, { command(.cursorAddNextMatch) },
                               { key("x", code: 7) }],
                 { doc.mutableString == "x bar x" && heads() == [1, 7] && indexOK() }),
                ("selectall", [{ start("foo bar foo", carets: [1]) },
                               { command(.cursorSelectAllMatches) }, { key("x", code: 7) }],
                 { doc.mutableString == "x bar x" && heads() == [1, 7] && indexOK() }),
                ("selectunique", [{ start("foo bar baz", carets: [5]) }, { command(.cursorSelectAllMatches) }],
                 { text.carets == nil && text.selectedRange() == NSRange(location: 4, length: 3) }),
                ("addbelow", [{ start("abc\nabc", carets: [1]) },
                              { command(.cursorAddBelow) },
                              { key("-", code: 27) }],
                 { doc.mutableString == "a-bc\na-bc" && heads() == [2, 7] && indexOK() }),
                // Duplicate Line in multi-cursor mode collapses to the primary (the last added), then
                // duplicates its line only.
                ("linecmd", [{ start("ab\ncd\nef", carets: [0, 3]) }, { command(.lineDuplicate) }],
                 { doc.mutableString == "ab\ncd\ncd\nef" && text.carets == nil && indexOK() }),
                ("splitlines", [{ start("ab\ncd\nef", carets: [0]) },
                                { text.setSelectedRange(NSRange(location: 0, length: 7)) },
                                { command(.cursorSplitLines) }],
                 { heads() == [2, 5, 7] }),
                // ⌥⌫ at every caret (the real key path), then ⌃K's selector; undo restores the text.
                ("deleteword", [{ start("foo bar\nbaz qux", carets: [7, 15]) }, { key("\u{7F}", code: 51, flags: .option) }],
                 { doc.mutableString == "foo \nbaz " && heads() == [4, 9] && indexOK() }),
                ("deleteword", [{ text.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:))) }],
                 { doc.mutableString == "\n" && heads() == [0, 1] && indexOK() }),
                ("deleteword", [{ undoAll() }], { doc.mutableString == "foo bar\nbaz qux" && indexOK() }),
                ("deleteline", [{ start("ab cd\nef gh", carets: [3, 9]) },
                                { text.doCommand(by: #selector(NSResponder.deleteToEndOfParagraph(_:))) }],
                 { doc.mutableString == "ab \nef " && heads() == [3, 7] && indexOK() }),
                // Page Down (the real key) and the other scroll commands scroll without collapsing.
                ("scroll", [{
                    start(String(repeating: "line\n", count: 400), carets: [0, 5])
                    text.scrollRangeToVisible(NSRange(location: 0, length: 0))
                }, { key("\u{F72D}", code: 121, flags: .function) },
                   { text.doCommand(by: #selector(NSResponder.scrollLineDown(_:))) },
                   { text.doCommand(by: #selector(NSResponder.scrollToEndOfDocument(_:))) }],
                 { heads() == [0, 5] && text.visibleRect.minY > 0 }),
                ("scroll", [{ text.doCommand(by: #selector(NSResponder.scrollToBeginningOfDocument(_:))) },
                            { text.doCommand(by: #selector(NSResponder.scrollPageDown(_:))) },
                            { text.doCommand(by: #selector(NSResponder.scrollPageUp(_:))) },
                            { text.doCommand(by: #selector(NSResponder.scrollLineUp(_:))) },
                            { text.doCommand(by: #selector(NSResponder.centerSelectionInVisibleArea(_:))) }],
                 { heads() == [0, 5] }),
                // Copy and Cut with every caret empty: disabled, and nothing happens.
                ("copyempty", [{
                    start("ab\ncd", carets: [0, 3])
                    pasteboard.clearContents()
                    pasteboard.setString("keep", forType: .string)
                }, { text.copy(nil) }, { text.cut(nil) }],
                 {
                     let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
                     let cutItem = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
                     return !text.validateMenuItem(copyItem) && !text.validateMenuItem(cutItem)
                         && pasteboard.string(forType: .string) == "keep" && doc.mutableString == "ab\ncd"
                         && heads() == [0, 3]
                 }),
                // ⌘D from an empty caret matches whole words: "foobar" and "xfoo" are skipped.
                ("wholeword", [{ start("foo foobar xfoo foo", carets: [1]) },
                               { command(.cursorAddNextMatch) }, { command(.cursorAddNextMatch) },
                               { key("x", code: 7) }],
                 { doc.mutableString == "x foobar xfoo x" && heads() == [1, 15] }),
                ("wholeword", [{ start("id = width + valid(id)", carets: [1]) },
                               { command(.cursorSelectAllMatches) }, { key("k", code: 40) }],
                 { doc.mutableString == "k = width + valid(k)" }),
                // An add command while composing in single-cursor mode commits the marked text first, with
                // NSTextView's own undo; undo then goes back to the start text exactly.
                ("imeadd", [{ start("ab\ncd", carets: [1]) }, { mark("\u{B4}") }, { command(.cursorAddBelow) },
                            { key("Y", code: 16) }],
                 { doc.mutableString == "a\u{B4}Yb\ncdY" && heads() == [3, 8] && !text.hasMarkedText() }),
                ("imeadd", [{ undoAll() }],
                 { doc.mutableString == "ab\ncd" && !text.hasMarkedText() && indexOK() }),
                // The same in multi-cursor mode: the marked text is committed at the primary with its own step.
                ("imeaddmulti", [{ start("ab\ncd\nef", carets: [0, 3]) }, { key("X", code: 7) }, { mark("\u{B4}") },
                                 { command(.cursorAddBelow) }, { undoAll() }],
                 { doc.mutableString == "ab\ncd\nef" && !text.hasMarkedText() && indexOK() }),
                // ⌥-click while composing in single-cursor mode (a mouse-up is queued so the click ends at once).
                ("imeclick", [{ start("ab\ncd", carets: [1]) }, { mark("\u{B4}") }, {
                    guard let lm = text.layoutManager, let tc = text.textContainer else { return }
                    let glyph = lm.glyphIndexForCharacter(at: 5)
                    let r = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc)
                    let o = text.textContainerOrigin
                    let p = text.convert(NSPoint(x: r.minX + o.x + 1, y: r.midY + o.y), to: nil)
                    @MainActor func mouse(_ type: NSEvent.EventType) -> NSEvent {
                        NSEvent.mouseEvent(with: type, location: p, modifierFlags: .option,
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 1)!
                    }
                    NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
                    text.mouseDown(with: mouse(.leftMouseDown))
                }, { key("Y", code: 16) }, { undoAll() }],
                 { doc.mutableString == "ab\ncd" && !text.hasMarkedText() && indexOK() }),
                // Composition cancelled (marked text set to "") over selections: undo still restores the start.
                ("imecancel", [{ start("ab\ncd\nef", carets: [0, 3]) }, { key("X", code: 7) },
                               { text.setCarets(CaretSet([Caret(anchor: 1, head: 3), Caret(anchor: 5, head: 7)], primary: 1)) },
                               { mark("\u{B4}") }, { mark("") }],
                 { doc.mutableString == "Xab\nX\nef" && heads() == [3, 5] && !text.hasMarkedText() }),
                ("imecancel", [{ undoAll() }], { doc.mutableString == "ab\ncd\nef" && indexOK() }),
                // Composition ended by unmarkText: committed at the primary with its own undo step.
                ("imeunmark", [{ start("ab\ncd\nef", carets: [0, 3]) }, { key("X", code: 7) },
                               { text.setCarets(CaretSet([Caret(anchor: 1, head: 3), Caret(anchor: 5, head: 7)], primary: 1)) },
                               { mark("\u{B4}") }, { text.unmarkText() }, { key("Y", code: 16) }],
                 { doc.mutableString == "XY\nX\u{B4}Y\nef" && heads() == [2, 6] && !text.hasMarkedText() }),
                ("imeunmark", [{ undoAll() }], { doc.mutableString == "ab\ncd\nef" && indexOK() }),
                // Virtual space: ⌥-drag's column (its own code path) past three uneven line ends, then a
                // keystroke pads each line to the column; one undo removes the spaces with the text.
                ("virtualpad", [{ start("ab\nabcd\na", carets: [0]) },
                                { text.setRectangle(anchor: 2, head: 9, anchorColumn: 6, headColumn: 6) },
                                { key("x", code: 7) }],
                 { doc.mutableString == "ab    x\nabcd  x\na     x" && heads() == [7, 15, 23] && indexOK() }),
                ("virtualpad", [{ _ = text.tryToPerform(Selector(("undo:")), with: nil) }],
                 { doc.mutableString == "ab\nabcd\na" && !tab.undoManager.canUndo && indexOK() }),
                // One caret in virtual space stays in multi-cursor mode; ⌫ moves it left with no text change
                // or undo step; typing pads and returns to one native caret; Esc leaves the text alone.
                ("virtualone", [{ start("ab\ncd", carets: [0]) },
                                { text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 3)], primary: 0)) },
                                { key("\u{7F}", code: 51) }],
                 { doc.mutableString == "ab\ncd" && text.carets?.carets == [Caret(anchor: 2, head: 2, pad: 2)]
                     && !tab.undoManager.canUndo && text.hidesNativeCaret }),
                ("virtualone", [{ key("x", code: 7) }],
                 { doc.mutableString == "ab  x\ncd" && text.carets == nil && !text.hidesNativeCaret
                     && text.selectedRange() == NSRange(location: 5, length: 0) }),
                ("virtualone", [{ text.setCarets(CaretSet([Caret(anchor: 8, head: 8, pad: 2)], primary: 0)) },
                                { text.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }],
                 { doc.mutableString == "ab  x\ncd" && text.carets == nil
                     && text.selectedRange() == NSRange(location: 8, length: 0) }),
                // The native insertion point (an NSTextInsertionIndicator subview) is hidden while the
                // primary is padded and shown again however multi-cursor mode ends: Esc, a plain click, a
                // foreign storage edit, and a foreign edit while the indicator is out of the view. The
                // harness window is never key, so AppKit makes no indicator: a probe stands in for it.
                ("indicatoresc", [{ start("ab\ncd", carets: [0]); text.addSubview(probe) },
                                  { text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 3)], primary: 0)) }],
                 { probe.displayMode == .hidden }),
                ("indicatoresc", [{ text.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }],
                 { text.carets == nil && indicatorsShown() }),
                ("indicatorclick", [{ text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 3)], primary: 0)) },
                                    { click(at: 1) }],
                 { text.carets == nil && probe.superview === text && indicatorsShown() }),
                ("indicatorforeign", [{ text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(5)], primary: 0)) },
                                      { doc.replaceCharacters(in: NSRange(location: 0, length: 0), with: "z") }],
                 { text.carets == nil && indicatorsShown() }),
                ("indicatordetached", [{ text.setCarets(CaretSet([Caret(anchor: 3, head: 3, pad: 3)], primary: 0)) },
                                       { probe.removeFromSuperview() },
                                       { doc.replaceCharacters(in: NSRange(location: 0, length: 0), with: "z") },
                                       { text.addSubview(probe) }],
                 { text.carets == nil && probe.displayMode == .automatic && indicatorsShown() }),
                ("indicatordetached", [{ probe.removeFromSuperview() }], { true }),
                // A dead key at padded carets: the lines are padded first (its own undo), then the composed
                // character goes in at every caret; undo goes back to the start text.
                ("virtualdead", [{ start("ab\ncd", carets: [0]) },
                                 { text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 2),
                                                            Caret(anchor: 5, head: 5, pad: 1)], primary: 1)) },
                                 { mark("\u{B4}") },
                                 { text.insertText("\u{E9}", replacementRange: NSRange(location: NSNotFound, length: 0)) }],
                 { doc.mutableString == "ab  \u{E9}\ncd \u{E9}" && heads() == [5, 10] && !text.hasMarkedText()
                     && indexOK() }),
                ("virtualdead", [{ undoAll() }], { doc.mutableString == "ab\ncd" && indexOK() }),
                // Cancelled composition: the padding stays as typed text; undo removes it.
                ("virtualdead", [{ start("ab\ncd", carets: [0]) },
                                 { text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 2),
                                                            Caret(anchor: 5, head: 5, pad: 1)], primary: 1)) },
                                 { mark("\u{B4}") }, { mark("") }],
                 { doc.mutableString == "ab  \ncd " && !text.hasMarkedText() }),
                ("virtualdead", [{ undoAll() }], { doc.mutableString == "ab\ncd" && indexOK() }),
                // One padded caret: after padding it is single-cursor mode and NSTextView composes.
                ("virtualdead", [{ start("ab", carets: [0]) },
                                 { text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 2)], primary: 0)) },
                                 { mark("\u{B4}") },
                                 { text.insertText("\u{E9}", replacementRange: NSRange(location: NSNotFound, length: 0)) }],
                 { doc.mutableString == "ab  \u{E9}" && text.carets == nil && !text.hasMarkedText() }),
                ("virtualdead", [{ undoAll() }], { doc.mutableString == "ab" && indexOK() }),
                // Return in virtual space adds no trailing spaces.
                ("virtualreturn", [{ start("ab\ncd", carets: [0]) },
                                   { text.setCarets(CaretSet([Caret(anchor: 2, head: 2, pad: 2),
                                                              Caret(anchor: 5, head: 5, pad: 1)], primary: 1)) },
                                   { key("\r", code: 36) }],
                 { doc.mutableString == "ab\n\ncd\n" && heads() == [3, 7] && indexOK() }),
                ("esc", [{ start("ab\ncd\nef", carets: [0, 3]) },
                         { text.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }],
                 { text.carets == nil && text.selectedRange() == NSRange(location: 3, length: 0) }),
            ]

            var index = 0, action = 0
            @MainActor func next() {
                guard index < steps.count else {
                    pasteboard.releaseGlobally()
                    print("perf multicheck=ok")
                    return finish()
                }
                let step = steps[index]
                if action < step.actions.count {
                    step.actions[action]()
                    action += 1
                    // End the event, as a real keystroke's does: AppKit closes the undo group it opened
                    // when an event is dequeued, and a background app gets none of its own.
                    NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                       timestamp: 0, windowNumber: 0, context: nil,
                                                       subtype: 0, data1: 0, data2: 0)!, atStart: false)
                } else {
                    guard step.check() else {
                        print("multicheck \(step.name): text=\(String(reflecting: doc.string)) carets=\(String(describing: heads())) sel=\(text.selectedRange())")
                        pasteboard.releaseGlobally()
                        return fail(step.name)
                    }
                    index += 1
                    action = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { next() } }
            }
            next()
        }
    }

    private static func fail(_ step: String) {
        print("perf multicheck=fail:\(step)")
        fflush(stdout)
        exit(1)
    }

    private static func scroll(_ tab: Tab) {
        guard let view = tab.view else { return finish() }
        let clip = view.scroll.contentView
        var drag: [Double] = []
        var steps: [Double] = []
        var stepWork: [Double] = [], stepCPU: [Double] = [], stepLate: [Double] = []
        var stepFlush: [Double] = [], stepGapCPU: [Double] = [], stepSwitches: [Double] = []
        var lastCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let dragFrames = 600, stepFrames = 300
        var frame = 0
        var last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let height = view.text.frame.height - clip.bounds.height
                let y: CGFloat
                if frame < dragFrames {
                    y = height * CGFloat(frame + 1) / CGFloat(dragFrames)
                } else if frame < dragFrames + stepFrames {
                    y = height / 2 + CGFloat(frame - dragFrames) * 40
                } else {
                    scrollTimer?.invalidate()
                    summarize("drag_frame", drag)
                    summarize("step_frame", steps)
                    // The step frames split: wall time of the work, CPU time of the work, and how late
                    // the timer fired (load or a busy main thread).
                    summarize("step_work", stepWork)
                    summarize("step_cpu", stepCPU)
                    summarize("step_late", stepLate)
                    // Where a slow step went: waiting in CATransaction.flush, main-thread CPU between
                    // frames (work that could delay the timer), involuntary context switches (load).
                    summarize("step_flush", stepFlush)
                    summarize("step_gap_cpu", stepGapCPU)
                    summarize("step_preempted", stepSwitches)
                    report("final_height_pt", view.text.frame.height)
                    return finish()
                }
                let t0 = CACurrentMediaTime()
                let c0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                var usage0 = rusage(); getrusage(RUSAGE_SELF, &usage0)
                clip.scroll(to: NSPoint(x: 0, y: y))
                view.scroll.reflectScrolledClipView(clip)
                view.scroll.window?.displayIfNeeded()
                let tf = CACurrentMediaTime()
                CATransaction.flush()
                let t1 = CACurrentMediaTime()
                var usage1 = rusage(); getrusage(RUSAGE_SELF, &usage1)
                let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c0) / 1e6
                // Work time of this frame; a frame that also started late (main thread busy) counts the delay.
                let late = max(0, (t0 - last) * 1000 - 1000.0 / 60 - 2)
                let sample = (t1 - t0) * 1000 + late
                if frame < dragFrames {
                    drag.append(sample)
                } else {
                    steps.append(sample)
                    stepWork.append((t1 - t0) * 1000)
                    stepCPU.append(cpu)
                    stepLate.append(late)
                    stepFlush.append((t1 - tf) * 1000)
                    stepGapCPU.append(Double(c0 - lastCPU) / 1e6)
                    stepSwitches.append(Double(usage1.ru_nivcsw - usage0.ru_nivcsw))
                }
                last = t0
                lastCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                frame += 1
            }
        }
        scrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static var scrollTimer: Timer?

    // MARK: Helpers

    /// The tab is in front, loaded, and its editor is in the window with text in it.
    /// The text is drawn, or (a right-to-left line too long to lay out) the notice is up in its place.
    private static func textShown(_ tab: Tab) -> Bool {
        if !tab.isLoading, tab.isLoaded, tab.rightToLeftLineLength != nil { return true }
        guard !tab.isLoading, tab.isLoaded, let view = tab.view, view.scroll.window != nil else { return false }
        return tab.storage.length > 0
    }

    /// Calls `body` once, at the end of the first run-loop pass where `condition` holds, after Core
    /// Animation's commit (and an explicit display + flush, in case nothing was drawn yet).
    private static func whenFrame(_ condition: @escaping @MainActor () -> Bool, _ body: @escaping @MainActor () -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true,
                                                          2_000_001) { obs, _ in
            MainActor.assumeIsolated {
                guard condition() else { return }
                CFRunLoopObserverInvalidate(obs)
                wc.window?.displayIfNeeded()
                CATransaction.flush()
                body()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private static func summarize(_ name: String, _ samples: [Double]) {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return }
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))] }
        report("\(name)_count", Double(sorted.count))
        report("\(name)_median_ms", pct(0.5))
        report("\(name)_p95_ms", pct(0.95))
        report("\(name)_p99_ms", pct(0.99))
        report("\(name)_max_ms", sorted.last!)
        report("\(name)_over_16ms", Double(sorted.filter { $0 > 16.7 }.count))
    }

    private static func reportMemory() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        report("rss_mb", Double(info.resident_size) / 1_048_576)
        report("footprint_mb", Double(info.phys_footprint) / 1_048_576)
    }

    private static func ms(since date: Date) -> Double { Date().timeIntervalSince(date) * 1000 }

    private static func report(_ key: String, _ value: Double) {
        print("perf \(key)=\(String(format: "%.1f", value))")
        fflush(stdout)
    }

    private static func finish() { exit(0) }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
#endif
