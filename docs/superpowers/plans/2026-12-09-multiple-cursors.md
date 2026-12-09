# Multiple Cursors Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sublime/VS Code style multiple cursors in Texy's editor, with zero startup cost and minimal per-keystroke cost.

**Architecture:**
- A pure, Foundation-only model in TexyCore: carets, the edits, moves and ways of adding carets. It is
  fully unit-tested.
- `EditorTextView` holds an optional `CaretSet`. When it is nil, nothing changes. When it is set, the view
  intercepts typing, key commands, the mouse and the clipboard, and applies each edit to all carets as one
  storage edit.
- App-level behaviour is checked by a `multicheck` scenario in the PerfHarness (the TEXY_PERF build).
  Its cost is measured by a `multitype` scenario.

**Tech Stack:** Swift 6, AppKit, TextKit 1 (`NSTextView`, `NSLayoutManager`), Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-09-multiple-cursors-design.md`

## Global Constraints

- **macOS 14+.** Swift 6 strict concurrency. The UI code is `@MainActor`.
- **No new dependencies.**
- **TexyCore is Foundation-only.** No AppKit imports.
- **Offsets are UTF-16, as `NSString`/`NSRange` use them.** Never copy the document:
  - read it through `textStorage.mutableString`
  - never call `.string` on the storage on an edit path
- **Single-cursor mode** (`carets == nil`) adds only an `if carets != nil` check on the key, mouse and
  selection paths:
  - no observers
  - no allocations
  - no work at launch
- **Cap:** `CaretSet.limit = 10_000`. Adding past it returns nil from the model, and the app beeps.
- **Default keys:**
  - "Add Cursor Above": `cmd+alt+up`
  - "Add Cursor Below": `cmd+alt+down`
  - "Add Next Match": `cmd+d`
  - "Split Selection into Lines": `cmd+shift+l`
- **Gates:**
  - `scripts/test.sh` exits 0.
  - The startup A/B is `scripts/measure-startup.sh`, head ≤ base + 10 ms.
  - Single-cursor typing per key with `scripts/measure-perf.sh type:<1M-row CSV>:200` is within 10% of base.
- **Commits:** no Co-Authored-By or "Generated with" lines, and no personal email.
- **Testing on this Mac:**
  - Never touch `~/Library/Application Support/Texy`. Use a temporary `TEXY_SUPPORT_DIR`.
  - Never kill processes by name. Kill by PID.
  - Screenshots capture Texy windows by window ID only.

## Review Focus

1. **A dead key or IME at several carets.**
   - Input: ⌥e then e (marked text) on a US layout.
   - Expected: é at every caret, and the carets stay.
   - Pinned by Task 4 (the `multicheck` "marked" step) and Task 1 (`shiftedForEdit`).
2. **Undo right after multi-typing, then more typing.**
   - Expected: one undo restores the text, the view is back to one cursor, and no stale carets crash.
   - Pinned by Task 4 (`multicheck` "undo" step).
3. **CRLF files.**
   - Expected: Delete before a CRLF removes both characters, and → steps over CRLF as one.
   - Pinned by Task 1 and Task 2 tests.
4. **Emoji and combining marks.**
   - Expected: Delete and ←/→ act on the whole composed character.
   - Pinned by Task 1 and Task 2 tests.
5. **Carets running into each other.**
   - Input: Delete at adjacent carets, or a caret at offset 0 or at the end.
   - Expected: the carets merge without overlapping replacements, and there are no out-of-range offsets.
   - Pinned by Task 1 tests.

---

### Task 1: Caret model and edits (TexyCore)

**Files:**
- Create: `TexyCore/Text/MultiCursor.swift`
- Test: `Tests/TexyCoreTests/MultiCursorTests.swift`

**Interfaces:**
- Produces:
  - **`public struct Caret: Equatable, Sendable`**
    - stored properties: `anchor: Int`, `head: Int`, `goalColumn: Int?` (default nil)
    - `init(_ offset: Int)`
    - `init(anchor: Int, head: Int)`
    - `var range: NSRange` (min..max)
    - `var isEmpty: Bool`
  - **`public struct CaretSet: Equatable, Sendable`**
    - `public static let limit = 10_000`
    - `public private(set) var carets: [Caret]`, sorted by `range.location`
    - `public private(set) var primary: Int`, the index of the last-added caret
    - `public init?(_ carets: [Caret], primary: Int)`. It returns nil when `carets.count > limit`. It
      normalizes: sorts, then merges carets whose ranges overlap. Two empty carets at the same offset also
      merge, and so does an empty caret touching a selection's end. The merged caret keeps the head
      direction of the later one, and `primary` follows its caret through the merge.
    - `public var primaryCaret: Caret`
    - `public func adding(_ caret: Caret) -> CaretSet?` makes the new caret primary. It returns nil at
      the limit.
    - `public func shiftedForEdit(at range: NSRange, changeInLength: Int) -> CaretSet` is for an edit
      made outside the model, such as marked text at the primary caret. Carets after the edit shift by
      `changeInLength`. Carets inside it move to its new end.
  - **`public struct Replacement: Equatable, Sendable`**: `range: NSRange`, `string: String`
  - **`public struct MultiEdit: Equatable, Sendable`**
    - `replacements: [Replacement]`: ascending, non-overlapping, in original-text coordinates
    - `carets: CaretSet`: in post-edit coordinates
  - **`public enum MultiCursor`**
    - `public static func insert(_ text: String, at set: CaretSet, in doc: NSString) -> MultiEdit`
    - `public static func paste(_ clip: String, at set: CaretSet, in doc: NSString) -> MultiEdit`
    - `public static func deleteBackward(at set: CaretSet, in doc: NSString) -> MultiEdit?`
    - `public static func deleteForward(at set: CaretSet, in doc: NSString) -> MultiEdit?`
    - `public static func copyText(at set: CaretSet, in doc: NSString, lineBreak: String) -> String?`
- After an insert, each caret is empty and sits after its inserted text. After a delete, each caret is
  empty at the start of its deleted range.

- [ ] **Step 1: Write the failing tests** in `MultiCursorTests.swift`.

  Use a helper `apply(_ e: MultiEdit, to: String) -> String`, which applies the replacements from the end
  backwards.

  ```swift
  @Test func insertAtThreeCarets() {
      let s = CaretSet([Caret(0), Caret(3), Caret(6)], primary: 2)!
      let e = MultiCursor.insert("X", at: s, in: "ab\ncd\nef")
      #expect(apply(e, to: "ab\ncd\nef") == "Xab\nXcd\nXef")
      #expect(e.carets.carets.map(\.head) == [1, 5, 9])
      #expect(e.carets.primary == 2)
  }
  @Test func insertReplacesSelections() {          // "ab" and "ef" selected
      let s = CaretSet([Caret(anchor: 0, head: 2), Caret(anchor: 6, head: 8)], primary: 0)!
      #expect(apply(MultiCursor.insert("-", at: s, in: "ab\ncd\nef"), to: "ab\ncd\nef") == "-\ncd\n-")
  }
  @Test func normalizeMergesOverlapsAndDuplicates() {
      let s = CaretSet([Caret(4), Caret(anchor: 1, head: 5), Caret(4), Caret(8)], primary: 3)!
      #expect(s.carets.map(\.range) == [NSRange(location: 1, length: 4), NSRange(location: 8, length: 0)])
      #expect(s.primary == 1)
  }
  @Test func limit() {
      #expect(CaretSet((0..<10_001).map { Caret($0) }, primary: 0) == nil)
      let full = CaretSet((0..<10_000).map { Caret($0 * 2) }, primary: 0)!
      #expect(full.adding(Caret(20_001)) == nil)
  }
  @Test func deleteBackwardRemovesCRLFAsOne() {
      let s = CaretSet([Caret(4)], primary: 0)!       // "ab\r\ncd": caret after CRLF
      #expect(apply(MultiCursor.deleteBackward(at: s, in: "ab\r\ncd")!, to: "ab\r\ncd") == "abcd")
  }
  @Test func deleteBackwardRemovesComposedCharacter() {
      let t = "a👍🏽b" as NSString                      // the emoji is 4 UTF-16 units
      let s = CaretSet([Caret(5)], primary: 0)!
      #expect(apply(MultiCursor.deleteBackward(at: s, in: t)!, to: t as String) == "ab")
  }
  @Test func adjacentDeletesMergeWithoutOverlap() {
      let s = CaretSet([Caret(1), Caret(2)], primary: 1)!
      let e = MultiCursor.deleteBackward(at: s, in: "abc")!
      #expect(apply(e, to: "abc") == "c")
      #expect(e.carets.carets == [Caret(0)])
  }
  @Test func deleteAtEdgesIsNilOrSkips() {
      #expect(MultiCursor.deleteBackward(at: CaretSet([Caret(0)], primary: 0)!, in: "ab") == nil)
      #expect(MultiCursor.deleteForward(at: CaretSet([Caret(2)], primary: 0)!, in: "ab") == nil)
      let mixed = MultiCursor.deleteBackward(at: CaretSet([Caret(0), Caret(2)], primary: 0)!, in: "ab")!
      #expect(apply(mixed, to: "ab") == "a")
  }
  @Test func pasteDistributesOneLinePerCaret() {
      let s = CaretSet([Caret(0), Caret(3)], primary: 0)!
      #expect(apply(MultiCursor.paste("1\n2\n", at: s, in: "ab\ncd"), to: "ab\ncd") == "1ab\n2cd")
      #expect(apply(MultiCursor.paste("1\n2\n3", at: s, in: "ab\ncd"), to: "ab\ncd") == "1\n2\n3ab\n1\n2\n3cd")
  }
  @Test func copyJoinsSelectionsSkippingEmpty() {
      let s = CaretSet([Caret(anchor: 0, head: 2), Caret(4), Caret(anchor: 6, head: 8)], primary: 0)!
      #expect(MultiCursor.copyText(at: s, in: "ab\ncd\nef", lineBreak: "\n") == "ab\nef")
      #expect(MultiCursor.copyText(at: CaretSet([Caret(1), Caret(4)], primary: 0)!, in: "ab\ncd", lineBreak: "\n") == nil)
  }
  @Test func shiftForOutsideEdit() {
      let s = CaretSet([Caret(1), Caret(5)], primary: 0)!
      let shifted = s.shiftedForEdit(at: NSRange(location: 1, length: 0), changeInLength: 1)  // marked "´" at caret 1
      #expect(shifted.carets.map(\.head) == [2, 6])
  }
  ```

- [ ] **Step 2: Run the tests to confirm they fail.**
  Run `scripts/test.sh MultiCursorTests`. Expected: a build failure, because `Caret` is not defined.

- [ ] **Step 3: Implement `MultiCursor.swift` to the interfaces above.**
  - Composed characters: `doc.rangeOfComposedCharacterSequence(at:)`. CRLF is one unit in both
    directions.
  - Paste:
    - Split the clip on LF, CR and CRLF.
    - A single trailing line break doesn't count as a line.
    - Distribute only when the line count equals `carets.count`. Each caret then gets its line without
      the break.
  - Two deletes whose ranges would overlap or touch are merged into one replacement before the result
    `CaretSet` is built.

- [ ] **Step 4: Run the tests.** Run `scripts/test.sh MultiCursorTests`. Expected: all pass.

- [ ] **Step 5: Commit.** `git commit -m "core: caret set and multi-cursor edits"`

### Task 2: Caret moves (TexyCore)

**Files:**
- Modify: `TexyCore/Text/MultiCursor.swift`
- Test: `Tests/TexyCoreTests/MultiCursorMoveTests.swift`

**Interfaces:**
- Consumes: Task 1's `Caret` and `CaretSet`.
- Produces:
  - `public enum CaretMotion: Sendable`, with cases `left, right, up, down, wordLeft, wordRight,
    lineStart, lineEnd, documentStart, documentEnd`
  - `public static func move(_ set: CaretSet, _ motion: CaretMotion, extend: Bool, in doc: NSString) -> CaretSet`
- **Rules:**
  - **←/→ without `extend`:** a non-empty caret collapses to its start or end without moving further.
    Otherwise it steps one composed character, and CRLF is one step.
  - **With `extend`:** only `head` moves.
  - **Up/down:**
    - Keep the column in UTF-16 units from the line start, stored in `goalColumn`. It is set on the
      first vertical move and cleared by any other motion.
    - Clamp to the target line's content length, snapped down to a composed-character boundary.
    - Up on the first line goes to offset 0. Down on the last line goes to the end of the document.
  - **Words:** a word is a run of `CharacterSet.alphanumerics` plus "_".
    - ⌥→ skips non-word characters, then one word.
    - ⌥← does the mirror.
  - **Line start and end:** the start of the line, or the end of its content before the terminator.
  - **Result:** normalized by `CaretSet`. The primary is kept.

- [ ] **Step 1: Write the failing tests.**

  ```swift
  @Test func rightCollapsesSelectionThenSteps() {
      let s = CaretSet([Caret(anchor: 0, head: 2)], primary: 0)!
      #expect(MultiCursor.move(s, .right, extend: false, in: "abc").carets == [Caret(2)])
  }
  @Test func rightStepsOverCRLFAndEmoji() {
      #expect(MultiCursor.move(CaretSet([Caret(2)], primary: 0)!, .right, extend: false, in: "ab\r\ncd").carets == [Caret(4)])
      #expect(MultiCursor.move(CaretSet([Caret(1)], primary: 0)!, .right, extend: false, in: "a👍🏽b").carets == [Caret(5)])
  }
  @Test func downKeepsGoalColumnThroughShortLine() {
      let t = "abcdef\nab\nabcdef" as NSString
      let one = MultiCursor.move(CaretSet([Caret(5)], primary: 0)!, .down, extend: false, in: t)
      #expect(one.carets.map(\.head) == [9])                 // clamped to the end of "ab"
      let two = MultiCursor.move(one, .down, extend: false, in: t)
      #expect(two.carets.map(\.head) == [15])                // back at column 5
  }
  @Test func upOnFirstLineGoesToStart() {
      #expect(MultiCursor.move(CaretSet([Caret(2)], primary: 0)!, .up, extend: false, in: "abc\nd").carets == [Caret(0)])
  }
  @Test func caretsMergeWhenMovesMeet() {
      let s = CaretSet([Caret(0), Caret(1)], primary: 1)!
      #expect(MultiCursor.move(s, .left, extend: false, in: "ab").carets == [Caret(0)])
  }
  @Test func extendMovesHeadOnly() {
      let s = MultiCursor.move(CaretSet([Caret(1)], primary: 0)!, .lineEnd, extend: true, in: "abc\nd")
      #expect(s.carets == [Caret(anchor: 1, head: 3)])
  }
  @Test func wordMoves() {
      let t = "foo_bar, baz" as NSString
      #expect(MultiCursor.move(CaretSet([Caret(0)], primary: 0)!, .wordRight, extend: false, in: t).carets == [Caret(7)])
      #expect(MultiCursor.move(CaretSet([Caret(12)], primary: 0)!, .wordLeft, extend: false, in: t).carets == [Caret(9)])
  }
  @Test func lineStartEndAroundCRLF() {
      let t = "ab\r\ncd" as NSString
      #expect(MultiCursor.move(CaretSet([Caret(1)], primary: 0)!, .lineEnd, extend: false, in: t).carets == [Caret(2)])
      #expect(MultiCursor.move(CaretSet([Caret(5)], primary: 0)!, .lineStart, extend: false, in: t).carets == [Caret(4)])
  }
  ```

- [ ] **Step 2: Run the tests to confirm they fail.** Run `scripts/test.sh MultiCursorMoveTests`.
  Expected: a build failure, because `CaretMotion` is missing.
- [ ] **Step 3: Implement `move` to the rules above.** Reuse `LineCommands.lineStart`, which is
  `internal` in TexyCore. Add a line-content-end helper beside it if none fits.
- [ ] **Step 4: Run the tests.** Run `scripts/test.sh MultiCursorMoveTests`. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "core: multi-cursor moves"`

### Task 3: Ways to add carets (TexyCore)

**Files:**
- Modify: `TexyCore/Text/MultiCursor.swift`
- Test: `Tests/TexyCoreTests/MultiCursorAddTests.swift`

**Interfaces:**
- Consumes: Task 1 and Task 2.
- Produces:
  - **`public static func addNextMatch(_ set: CaretSet, in doc: NSString) -> CaretSet?`**
    - An empty primary caret selects the word under it, or next to it, and returns. If there is no word,
      it returns nil.
    - Otherwise it searches the primary's selected text forward from the end of the last caret. The
      search is literal and case-sensitive, wraps to the document start, and skips ranges already
      selected. The match is added as the new primary.
    - It returns nil when nothing new is found or the set is at the limit.
  - **`public static func splitIntoLines(_ set: CaretSet, in doc: NSString) -> CaretSet?`**
    - For each non-empty caret, it puts an empty caret at the content end of every line the selection
      touches. On the last line, the caret goes at the selection end.
    - Empty carets stay as they are.
    - It returns nil if the result would exceed the limit.
  - **`public static func addVertical(_ set: CaretSet, up: Bool, in doc: NSString) -> CaretSet?`**
    - It adds an empty caret one line above the topmost caret (or below the bottommost), at the primary's
      column. Use `goalColumn` if set, else the head's column, clamped as in `move`.
    - It returns nil on the first or last line, or at the limit.
  - **`public static func rectangle(in doc: NSString, anchor: Int, head: Int, anchorColumn: Int, headColumn: Int) -> CaretSet?`**
    - This is for ⌥-drag. `anchor` and `head` are offsets on the first and last lines of the drag, in
      either order. The columns are UTF-16 columns.
    - It produces one caret per line from the anchor's line to the head's line, covering
      `min(column)..<max(column)` clamped to each line's content length. A zero-width drag gives empty
      carets.
    - The work is proportional to the lines covered.
    - The primary is the caret on the head's line.
    - It returns nil past the limit.

- [ ] **Step 1: Write the failing tests.**

  ```swift
  @Test func nextMatchSelectsWordThenAddsMatches() {
      let t = "foo bar foo foo" as NSString
      let word = MultiCursor.addNextMatch(CaretSet([Caret(1)], primary: 0)!, in: t)!
      #expect(word.carets == [Caret(anchor: 0, head: 3)])
      let two = MultiCursor.addNextMatch(word, in: t)!
      #expect(two.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
      #expect(two.primary == 1)
      let three = MultiCursor.addNextMatch(two, in: t)!
      #expect(MultiCursor.addNextMatch(three, in: t) == nil)  // all three taken
  }
  @Test func nextMatchWraps() {
      let s = CaretSet([Caret(anchor: 8, head: 11)], primary: 0)!
      #expect(MultiCursor.addNextMatch(s, in: "foo bar foo")!.carets.count == 2)
  }
  @Test func splitIntoLines() {
      let s = CaretSet([Caret(anchor: 1, head: 7)], primary: 0)!   // "ab\ncd\nef", from b to e
      #expect(MultiCursor.splitIntoLines(s, in: "ab\ncd\nef")!.carets.map(\.head) == [2, 5, 7])
  }
  @Test func addBelowUsesColumnAndStopsAtLastLine() {
      let t = "abc\nabc\nabc" as NSString
      let one = MultiCursor.addVertical(CaretSet([Caret(2)], primary: 0)!, up: false, in: t)!
      #expect(one.carets.map(\.head) == [2, 6])
      let two = MultiCursor.addVertical(one, up: false, in: t)!
      #expect(MultiCursor.addVertical(two, up: false, in: t) == nil)
  }
  @Test func rectangleClampsShortLines() {
      let t = "abcd\na\nabcd" as NSString
      let r = MultiCursor.rectangle(in: t, anchor: 1, head: 10, anchorColumn: 1, headColumn: 3)!
      #expect(r.carets.map(\.range) == [NSRange(location: 1, length: 2), NSRange(location: 6, length: 0),
                                        NSRange(location: 8, length: 2)])
      #expect(r.primary == 2)
  }
  ```

- [ ] **Step 2: Run the tests to confirm they fail.** Run `scripts/test.sh MultiCursorAddTests`.
- [ ] **Step 3: Implement the four functions.** For the search, use `doc.range(of:options:range:)` with
  `.literal`.
- [ ] **Step 4: Run the tests.** Run `scripts/test.sh MultiCursorAddTests`. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "core: add carets by match, line split, vertical and rectangle"`

### Task 4: Multi-cursor editing in the editor view

**Files:**
- Create: `Texy/Editor/EditorTextView+MultiCursor.swift`
- Modify: `Texy/Editor/EditorTextView.swift`. Add the `carets` storage and the hooks in `keyDown`,
  `mouseDown`, `setSelectedRanges`, `draw` and `drawBackground`.
- Modify: `Texy/Perf/PerfHarness.swift`. Add the `multicheck` scenario.

**Interfaces:**
- Consumes: Tasks 1–3 (`CaretSet`, `MultiCursor.*`).
- Produces, on `EditorTextView`. Tasks 5 and 6 call these:
  - `var carets: CaretSet?`. It is nil in single-cursor mode.
  - `func setCarets(_ set: CaretSet?)`
    - It sets the native selection to the primary's range, under an internal `applyingCarets` flag.
    - It invalidates the drawing of the extra carets.
    - A set with one caret becomes nil (back to single mode).
    - Entering multi mode registers one `NSTextStorage.didProcessEditingNotification` observer. Leaving
      removes it.
  - `func collapseCarets()` keeps only the primary, as the native selection.
  - `func applyMultiEdit(_ edit: MultiEdit, actionName: String)` is the only path that edits text in
    multi mode.

**Behaviour (from the spec):**

- **Intercepts.** These run only when `carets != nil`. When `!isEditable` or `blocksUndo` is true,
  edits beep.
  - **`insertText(_:replacementRange:)`:**
    - It calls `MultiCursor.insert`.
    - If `hasMarkedText()`, it first replaces the marked range at the primary.
    - It then inserts at the others. In practice, take carets from the set as shifted by the observer,
      and set the primary's range to the marked range.
  - **`doCommand(by:)`:**
    - The `moveX:` and `moveXAndModifySelection:` selectors map to `MultiCursor.move`. These include
      `moveLeft/Right/Up/Down`, `moveWordLeft/Right`, `moveToBeginningOfLine`, `moveToLeftEndOfLine`,
      `moveToEndOfLine`, `moveToRightEndOfLine`, `moveToBeginningOfDocument` and
      `moveToEndOfDocument`.
    - `deleteBackward:` and `deleteForward:` call the delete functions.
    - `insertNewline:` inserts `lineBreak`. `insertTab:` inserts `indentUnit`.
    - `cancelOperation:` (Esc) collapses.
    - Any other selector collapses, then goes to `super`.
  - **`copy(_:)`, `cut(_:)`, `paste(_:)`:**
    - Use `MultiCursor.copyText`, the delete of the selections, and `MultiCursor.paste` with the
      general pasteboard's plain string.
    - Copy and cut with no selected text beep.
  - **`selectAll(_:)`:** collapses, then goes to `super`.
- **`applyMultiEdit`:**
  - `breakUndoCoalescing` rules match single-cursor typing. A run of `insertText` calls is one undo step,
    broken by moves, clicks and other commands.
  - `shouldChangeText(inRanges:replacementStrings:)` is called with all the ranges.
  - Then, inside `textStorage.beginEditing()`/`endEditing()`, replace from last to first.
  - Then call `didChangeText()`, set the action name, and call `setCarets(edit.carets)`.
  - Finally, scroll the primary into view.
  - Undo and redo restore the text through the normal undo path. Any text change that doesn't come from
    `applyMultiEdit`, or from marked text at the primary, collapses.
  - The builder chooses how coalescing is achieved: NSTextView's multi-range undo, or Texy's own
    `registerUndo`. It must pass the `multicheck` undo step.
- **External changes,** seen by the observer:
  - Marked-text edits at the primary shift the carets (`shiftedForEdit`).
  - Any other edit collapses: undo, redo, find/replace, the agent, a reload.
  - A selection change not made under `applyingCarets` collapses: a plain click, the find bar, Go to
    Line.
- **Drawing:**
  - Draw only carets whose character falls in the visible character range. Find them by binary search
    over the sorted carets, using the glyph range of `visibleRect`.
  - Extra selections are filled in `drawBackground` with `selectedTextAttributes`' background colour.
  - Extra carets are drawn in `draw(_:)` after `super`: 1 pt (`max(1, backingScale)`) wide, in
    `insertionPointColor`, and not blinking.
  - When carets change, call `setNeedsDisplay(visibleRect)`.
- **The `multicheck` PerfHarness scenario** (`TEXY_PERF=multicheck`):
  - It opens an untitled tab with "ab\ncd\nef" and runs these steps, sending `keyDown` NSEvents as the
    existing `type:` scenario does. Each step checks the storage string and `carets`.
  - It prints `perf multicheck=ok`, or `perf multicheck=fail:<step>` and exits 1.
  - Steps:
    1. **"type":** carets at 0, 3 and 6, then type "X" and "Y". Expect "XYab\nXYcd\nXYef".
    2. **"undo":** one ⌘Z restores "ab\ncd\nef", and `carets == nil`. Typing "Z" afterwards works.
    3. **"delete":** carets at 1, 4 and 7, then Delete. Expect "b\nd\nf".
    4. **"paste":** a pasteboard of "1\n2\n3", carets at 0, 2 and 4. Expect "1b\n2d\n3f". Use a private
       `NSPasteboard(name:)`, never the general one, by giving the view a pasteboard override that
       defaults to `.general`.
    5. **"marked":** carets at 0 and 3. Call `setMarkedText("´", ...)`, then `insertText("é", ...)`.
       Expect "é" at both carets and two carets remaining.
    6. **"esc":** `cancelOperation` gives `carets == nil` with the selection at the former primary.

- [ ] **Step 1: Add the `multicheck` scenario first.** It fails to build until the API exists. Run
  `scripts/measure-perf.sh multicheck`. Expected: a build failure, or `fail`.
- [ ] **Step 2: Implement `EditorTextView+MultiCursor.swift` and the hooks.** Keep every hook in
  `EditorTextView.swift` behind a `carets != nil` (or `== nil`) check placed first.
- [ ] **Step 3: Run `scripts/measure-perf.sh multicheck`.** Expected: `perf multicheck=ok`.
- [ ] **Step 4: Run `scripts/test.sh`.** Expected: exit 0.
- [ ] **Step 5: Commit.** `git commit -m "editor: multi-cursor editing path"`

### Task 5: Gestures, commands and menu

**Files:**
- Modify: `TexyCore/Keys/CommandCatalog.swift`, `TexyCore/Keys/MenuLayout.swift`
- Modify: `Texy/AppDelegate.swift`, the `editor(...)` handlers near line 320
- Modify: `Texy/Editor/EditorTextView+MultiCursor.swift`, for the mouse
- Modify: `Texy/Perf/PerfHarness.swift`, to extend `multicheck`
- Test: `Tests/TexyCoreTests/MenuLayoutTests.swift`, `Tests/TexyCoreTests/KeymapTests.swift`, adjusted
  or extended

**Interfaces:**
- Consumes: Task 4's `carets`, `setCarets` and `collapseCarets`, and Task 3's add functions.
- Produces:
  - **The command IDs:**
    - `.cursorAddAbove = CommandID("cursor.addAbove")`, "Add Cursor Above", `cmd+alt+up`
    - `.cursorAddBelow = CommandID("cursor.addBelow")`, "Add Cursor Below", `cmd+alt+down`
    - `.cursorAddNextMatch = CommandID("cursor.addNextMatch")`, "Add Next Match", `cmd+d`
    - `.cursorSplitLines = CommandID("cursor.splitIntoLines")`, "Split Selection into Lines",
      `cmd+shift+l`
    - All are in the Edit menu, as a new section after the line commands:
      `[.cursorAddAbove, .cursorAddBelow, .cursorAddNextMatch, .cursorSplitLines]`.
  - **`EditorTextView` methods:** `addCursor(above: Bool)`, `addNextMatch()`, `splitIntoLines()`. Each
    builds the current set (`carets` ?? the native selection as one caret) and calls the model. A nil
    result beeps.
- **Ruling:** the spec says "all five" gestures go in the catalog. ⌥-click and ⌥-drag are mouse gestures,
  so only the four key commands are catalog commands.
- **Collapse first:** the existing `editor(...)` handlers (line commands), `gotoLine`, Find and the agent
  entry call `collapseCarets()` first. For Find and the agent this is defensive; Task 4's collapse rule
  covers them too.
- **Mouse:**
  - **⌥-mouseDown** starts a tracking loop (`window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp])`).
    - On mouse up without movement, it adds an empty caret at `characterIndexForInsertion(at:)`.
    - With movement, it sets `MultiCursor.rectangle(...)`. The columns are the offsets from each line's
      start. It updates live while dragging.
  - **Plain mouseDown** in multi mode: `collapseCarets()`, then `super`.
  - **⌥-drag replaces NSTextView's native rectangular selection.**

- [ ] **Step 1: Write the failing tests.**
  - `MenuLayoutTests`: the Edit menu contains the new section in the order above.
  - `KeymapTests`: the default keymap resolves `cmd+d` to `.cursorAddNextMatch` and `cmd+alt+up` to
    `.cursorAddAbove`, and has no duplicate default keys.
- [ ] **Step 2: Run `scripts/test.sh MenuLayoutTests` and `scripts/test.sh KeymapTests`.** Expected: FAIL.
- [ ] **Step 3: Implement** the catalog entries, the menu section, the handlers, the view methods and the
  mouse handling.
- [ ] **Step 4: Extend `multicheck`.**
  - **"nextmatch":** "foo bar foo" with the caret at 1. ⌘D twice, then type "x". Expect "x bar x".
  - **"addbelow":** "abc\nabc" with the caret at 1. ⌥⌘↓, then type "-". Expect "a-bc\na-bc".
  - **"linecmd":** in multi mode, Duplicate Line collapses first, then duplicates the primary's line only.
- [ ] **Step 5: Run `scripts/test.sh` and `scripts/measure-perf.sh multicheck`.** Expected: exit 0, and
  `perf multicheck=ok`.
- [ ] **Step 6: Check by hand in the Debug build,** with a temporary `TEXY_SUPPORT_DIR`. ⌥-click and
  ⌥-drag a column, then type. Take a screenshot by window ID and attach it to the task report.
- [ ] **Step 7: Commit.** `git commit -m "editor: multi-cursor commands, menu and mouse gestures"`

### Task 6: Performance gates

**Files:**
- Modify: `Texy/Perf/PerfHarness.swift`. Add `multitype:<path>:<cursors>:<count>`.
- Modify: `docs/superpowers/specs/2026-12-09-multiple-cursors-design.md`. Append a "Measured" section
  with the numbers.

**Interfaces:**
- Consumes: Task 4's `setCarets` and the existing `type:` scenario's key sending.
- **`multitype`:**
  - It opens the file and puts carets at the starts of the first `cursors` lines, using
    `MultiCursor.rectangle` with columns 0/0.
  - It sends `count` letter keystrokes as `type:` does.
  - It prints `perf multitype_per_key_ms=<median>` and `perf multitype_max_ms=<max>`.

- [ ] **Step 1: Implement `multitype`.**
- [ ] **Step 2: Make the fixtures,** if they are missing: `scripts/make-large-fixtures.sh`.
- [ ] **Step 3: Startup gate.** Run `scripts/measure-startup.sh` A/B against the commit before Task 1.
  Expected: head ≤ base + 10 ms.
- [ ] **Step 4: Single-cursor typing gate.**
  - Run `scripts/measure-perf.sh type:<1M-row CSV>:200 5` on base and on head.
  - Expected: the head's median per key is within 10% of the base's.
- [ ] **Step 5: Measure multi-cursor typing.**
  - Run `scripts/measure-perf.sh multitype:<1M-row CSV>:1000:100 3` and `…:10:100 3`.
  - Record the numbers.
  - If 1,000 carets cost more than 50 ms per key, profile with `scripts/trace-perf.sh` and fix it before
    finishing. The usual suspects are per-caret layout calls and drawing outside the visible rect.
- [ ] **Step 6: Commit.** `git commit -m "perf: multi-cursor measurements"`

### Task 7: Select All Matches and Sublime's add-cursor keys

Added at the owner's request after Task 5. The spec's Goals list both.

**Files:**
- Modify: `TexyCore/Text/MultiCursor.swift`
- Modify: `TexyCore/Keys/CommandCatalog.swift`, `TexyCore/Keys/MenuLayout.swift`
- Modify: `Texy/AppDelegate.swift`, `Texy/Editor/EditorTextView+MultiCursor.swift`
- Modify: `Texy/Perf/PerfHarness.swift`, to extend `multicheck`
- Test: `Tests/TexyCoreTests/MultiCursorAddTests.swift`, `MenuLayoutTests.swift`, `KeymapTests.swift` (and
  `KeyComboTests` catalog count)

**Interfaces:**
- Consumes: `CaretSet`, `CaretSet.limit`, the word-under-caret logic of `addNextMatch`, and the
  `editor(..., collapsing: false)` handler helper and `applyAdded` in the view.
- Produces:
  - **`public static func selectAllMatches(_ set: CaretSet, in doc: NSString) -> CaretSet?`**
    - With an empty primary, take the word under or next to it, as `addNextMatch` does. If there is no
      word, return nil.
    - Find every literal, case-sensitive, non-overlapping match of the primary's text in the whole
      document, scanning from offset 0. This one-shot command may scan the document.
    - The result is all the matches plus the existing carets. The primary is the match equal to the old
      primary's range.
    - Return nil when the result would exceed `limit`, or when nothing new is added.
  - **Command:** `.cursorSelectAllMatches = CommandID("cursor.selectAllMatches")`, "Select All
    Matches", default `ctrl+cmd+g`. It goes in the Edit section right after `.cursorAddNextMatch`.
  - **Default keys:** `.cursorAddAbove` becomes `keys("cmd+alt+up", "ctrl+shift+up")` and
    `.cursorAddBelow` becomes `keys("cmd+alt+down", "ctrl+shift+down")`.

- [ ] **Step 1: Write the failing tests.**

  ```swift
  @Test func selectAllMatchesFromWord() {
      let t = "foo bar foo foofoo" as NSString
      let s = MultiCursor.selectAllMatches(CaretSet([Caret(9)], primary: 0)!, in: t)!
      #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
                                        NSRange(location: 12, length: 3), NSRange(location: 15, length: 3)])
      #expect(s.primary == 1)
  }
  @Test func selectAllMatchesNonOverlapping() {
      let s = MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 2)], primary: 0)!, in: "aaaaa")!
      #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
  }
  @Test func selectAllMatchesNilWhenNothingNewOrOverLimit() {
      #expect(MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 3)], primary: 0)!, in: "foo bar") == nil)
      let many = String(repeating: "x ", count: 10_001) as NSString
      #expect(MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 1)], primary: 0)!, in: many) == nil)
  }
  ```

  Also:
  - `KeymapTests`: `ctrl+cmd+g` resolves to `.cursorSelectAllMatches`, and `ctrl+shift+up`/`down` resolve
    to add above and below.
  - `MenuLayoutTests`: the new item sits right after Add Next Match.
- [ ] **Step 2: Run the new tests to confirm they fail.** Run `scripts/test.sh MultiCursorAddTests` and
  `scripts/test.sh KeymapTests`.
- [ ] **Step 3: Implement** the model function, the catalog entries, the menu entry, the handler
  (`collapsing: false`) and an `EditorTextView.selectAllMatches()` that beeps on nil.
- [ ] **Step 4: Extend `multicheck`.** Add a "selectall" step: "foo bar foo" with the caret at 1, Select
  All Matches through its menu item, then type "x". Expect "x bar x".
- [ ] **Step 5: Run `scripts/test.sh` and `scripts/measure-perf.sh multicheck`.** Expected: exit 0, and
  `perf multicheck=ok`.
- [ ] **Step 6: Commit.** `git commit -m "editor: Select All Matches; Sublime add-cursor keys"`
