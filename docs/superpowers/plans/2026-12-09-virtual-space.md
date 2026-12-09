# Virtual Space for ⌥-drag and ⌥-click Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** ⌥-drag and ⌥-click past a line's end place cursors in virtual space, padded with spaces only when text goes in.

**Architecture:** `Caret` gains `pad` (columns of virtual space past the line's content end; only on empty carets at a
line's content end). The pure model turns pad into leading spaces on insert/paste and handles ⌫/← in virtual space;
the editor draws carets offset by pad and keeps a padded single caret in multi mode.

**Tech Stack:** Swift 6, AppKit, TextKit 1, Swift Testing.

**Spec:** docs/superpowers/specs/2026-12-09-multiple-cursors-design.md (Goals → Virtual space)

## Global Constraints
- Single-cursor mode (`carets == nil`) gains no work: no new code runs on its key, mouse or draw paths beyond existing nil checks.
- No startup work.
- `pad` is a display-column count; one pad column = one space character inserted.
- ⌥⌘↑/↓, ⌘D, ⌃⌘G, ⌘⇧L, Up/Down never create pad.

## Review Focus
- A padded caret whose line is edited by another caret's replacement keeps pad only while its offset is still the line's content end.
- Undo of a padded insert removes the spaces too (one step with the typed text).
- Two carets on one line merging (⌥-click twice past the same line end): keep one, the later-added one's pad.
- Copy with padded empty carets copies nothing; Cut likewise does nothing.
- Drawing: the primary's caret and extra carets appear at content end + pad × space width, and are not drawn at the content end.

### Task 1: Virtual space

**Files:**
- Modify: `TexyCore/Text/MultiCursor.swift`
- Modify: `Texy/Editor/EditorTextView+MultiCursor.swift`, `Texy/Editor/EditorTextView.swift` (only if a hook is needed)
- Modify: `Texy/Perf/PerfHarness.swift` (multicheck)
- Test: `Tests/TexyCoreTests/MultiCursorTests.swift`, `MultiCursorAddTests.swift`, `MultiCursorMoveTests.swift`

**Interfaces:**
- Produces:
  - `Caret.pad: Int` (default 0), included in `==`.
  - `MultiCursor.rectangle(in:anchor:head:anchorColumn:headColumn:tabWidth:virtualSpace:)`, with `virtualSpace: Bool = false`.
    When true, on a line where both edges' cells lie past the line's display width, the caret is empty at content end with
    `pad = headCell - lineDisplayWidth`. Where only the far edge lies past the end, the selection runs to content end, with pad 0.
  - `CaretSet`: a set whose only caret has `pad > 0` is kept as a multi set by the view (the view decides; the model just carries it).
  - insert / paste: a caret with pad inserts `pad` spaces before its text; the result carets have pad 0.
  - deleteBackward on an empty caret with pad > 0: no text change, pad − 1. deleteForward and the delete-to-motion commands with
    pad > 0: no text change, pad set to 0.
  - move: `.left` on pad > 0 → pad − 1; every other motion first drops pad, then moves as today.
  - `shiftedForEdit`: pad is kept only if the caret's offset is still at its line's content end after the shift; otherwise 0.
- Consumes: the existing rectangle display-column code, `CaretSet.adding`, `applyMultiEdit` (which must now accept edits that
  change carets but no text).

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func rectanglePastEndPads() {
    let doc = "ab\nabcd\na" as NSString
    // drag at display column 6 from line 0 to line 2, zero width
    let s = MultiCursor.rectangle(in: doc, anchor: 2, head: 9, anchorColumn: 6, headColumn: 6, virtualSpace: true)!
    #expect(s.carets.map(\.head) == [2, 7, 9])
    #expect(s.carets.map(\.pad) == [4, 2, 5])
}
@Test func insertPads() {
    let doc = "ab\nabcd\na" as NSString
    let set = MultiCursor.rectangle(in: doc, anchor: 2, head: 9, anchorColumn: 6, headColumn: 6, virtualSpace: true)!
    let e = MultiCursor.insert("x", into: set, in: doc)
    #expect(applying(e, to: "ab\nabcd\na") == "ab    x\nabcd  x\na     x")
    #expect(e.carets.carets.allSatisfy { $0.pad == 0 })
}
@Test func backspaceInVirtualSpaceMovesLeft() {
    let doc = "ab\nabcd" as NSString
    let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(anchor: 7, head: 7, pad: 1)], primary: 0)!
    let e = MultiCursor.deleteBackward(set, in: doc)
    #expect(e.replacements.isEmpty)
    #expect(e.carets.carets.map(\.pad) == [2, 0])
}
@Test func rectangleWithWidthClampsShortLines() {
    let doc = "abcdefgh\nab" as NSString
    let s = MultiCursor.rectangle(in: doc, anchor: 2, head: 11, anchorColumn: 2, headColumn: 6, virtualSpace: true)!
    #expect(s.carets.map(\.range) == [NSRange(location: 2, length: 4), NSRange(location: 11, length: 0)])
    #expect(s.carets.map(\.pad) == [0, 0])
}
```
(Adapt helper names such as `applying` and the exact `insert`/`MultiEdit` field names to what exists; keep the values.)
Also test: `.left` decrements pad; `.right`/`.down` drop pad; paste pads; ⌥⌫ with pad clears pad only; shiftedForEdit drops pad when
another replacement inserts text after the caret on its line; virtualSpace false keeps today's results.

- [ ] **Step 2: Run** `scripts/test.sh MultiCursorAddTests` (and the other two suites). Expected: compile failure on `pad` / `virtualSpace`.
- [ ] **Step 3: Implement the model**, then the view:
  - ⌥-drag passes `virtualSpace: true`; its head/anchor display columns already come from mouse x in space widths.
  - ⌥-click past a line's end adds an empty caret at content end with `pad = mouse cell − line display width` (no movement, as today).
  - A set whose only caret has pad > 0 stays in multi mode (`setCarets` must not collapse it to a native selection).
  - Drawing: carets with pad draw at content-end x + pad × space width (the primary too; hide the native insertion point while
    the primary has pad, in multi mode only).
  - `applyMultiEdit` accepts caret-only edits (no storage edit, no undo step).
- [ ] **Step 4: Extend multicheck** with a "virtualpad" step: text "ab\nabcd\na", set the rectangle above through the view's ⌥-drag
  code path (the rectangle call the mouse handler uses), type "x", expect "ab    x\nabcd  x\na     x"; undo once, expect the original.
- [ ] **Step 5: Run** `scripts/test.sh` (exit 0) and `scripts/measure-perf.sh multicheck` (`perf multicheck=ok`).
- [ ] **Step 6: Manual check** in a Debug build: ⌥-drag past line ends over three uneven lines, type "// TODO": the comments line up.
  Screenshot the Texy window by window ID into the scratchpad.
- [ ] **Step 7: Commit** `editor: virtual space for alt-drag and alt-click past line ends`
