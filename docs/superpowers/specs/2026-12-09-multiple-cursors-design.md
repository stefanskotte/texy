# Multiple cursors — design

Approved 2026-12-09. Target release: 0.1.2.

## Why

A user (LIV2, on Discord) asked for Sublime Text / VS Code style multi-line editing before trying Texy; the
owner promised it, and promised it would not slow Texy down. Texy's whole pitch is speed, so the feature
must cost nothing at startup and as little as possible while used.

## Goals

- Several cursors and selections at once, edited together.
- Ways to get them:
  - **⌥-click** adds a cursor.
  - **⌥-drag** makes a column: a cursor on each line (zero-width drag), or a selection on each line.
  - **⌥⌘↑ / ⌥⌘↓** adds a cursor on the line above or below, at the same column.
  - **⌘D** adds the next match of the newest selection. With an empty cursor, it first selects the word.
  - **⌘⇧L** puts a cursor at the end of each line that the selection touches.
  - **⌃⌘G** (Select All Matches) selects every match of the newest selection at once. With an empty
    cursor, it first takes the word under it. Past 10,000 matches it beeps and adds nothing. (Added
    2026-12-09 at the owner's request.)
  - **⌃⇧↑ / ⌃⇧↓** (Sublime's keys) are second defaults for add cursor above and below, next to ⌥⌘↑/↓.
  - All five go in the command catalog, so they can be rebound in Key Bindings and appear in the Edit
    menu. None of these keys is bound in Texy today.
- **Editing at every cursor:**
  - typed text (including IME-committed text)
  - Delete and Forward Delete, which remove a whole composed character, and CRLF as one unit
  - Return, which inserts the document's line break, and Tab, which inserts the indent unit
  - ←→↑↓, and the same with ⇧ to extend
  - ⌥←/⌥→ to jump by word, ⌘←/⌘→ to the line start and end, ⌘↑/⌘↓ to the document start and end
- **Clipboard:**
  - **Copy:** the selections joined by line breaks, in document order. Cursors with no selection
    contribute nothing, unless every cursor is empty, in which case nothing happens.
  - **Cut:** copies the same way, then deletes the selections.
  - **Paste:** one clipboard line per cursor when the clipboard's line count equals the cursor count;
    otherwise the whole clipboard goes in at each cursor.
- **Undo:** a run of typing at all cursors undoes as one step, breaking where single-cursor typing breaks
  today (cursor movement, a click, any other command). Undo and redo restore the text. Afterwards there is
  one cursor or selection, covering the edited range.
- **Back to one cursor:** Esc, a plain click, or Select All. The cursor you added last stays.
- At most **10,000** cursors. Adding past that beeps and adds nothing.

## Non-goals (first version)

- Find & Replace, Go to Line, the line commands, and the agent bar act on one cursor. Running any of them
  first collapses to the last-added cursor.
- Cursors are not saved in the session. A restored tab has one cursor.
- Up/Down move by text column, not by on-screen position, when word wrap is on. In wrapped lines a cursor
  jumps a whole line, not a visual row.
- The added cursors don't blink. Only the main cursor blinks.

## Anti-goals: any of these makes it a failure

- Any added work at launch, or before the first frame. The startup gate (`scripts/measure-startup.sh`,
  head ≤ base + 10 ms) must pass.
- Measurable added cost to single-cursor typing, scrolling or opening files. In single-cursor mode the
  only new work on a key or click path is one check that the cursor list is empty.
- With many cursors:
  - Layout or redraw of the whole document per keystroke.
  - Work proportional to the document size per keystroke. Edits must cost time proportional to the
    number of cursors, plus the edited lines.
  - Copying the document.
- Broken invariants that the existing single-cursor path keeps:
  - the find bar and line index stay in sync
  - the dirty state stays correct
  - the right-to-left long-line guard still applies
  - no edit while the tab is still loading (`blocksUndo`)

## Approaches considered

1. **Own cursor list on top of the TextKit 1 `NSTextView`** (chosen). `NSTextView` can hold several
   non-empty selections, but not empty ones, and typing replaces only one selection. So Texy keeps its own
   list, draws the extra cursors itself, and applies each edit to every cursor as one storage edit.
   Nothing about it exists until a second cursor is added.
2. **Native multiple selections only.** This can't represent bare cursors, so it fails the main use.
3. **Move to TextKit 2.** It has better multi-selection support, but it would throw away the large-file
   performance work, which is Texy's reason to exist. Rejected.

## How (decided)

- **The pure model goes in TexyCore**, Foundation-only, fully unit-tested:
  - a sorted, merged list of carets (anchor plus head, in UTF-16 offsets)
  - the edit operations (insert, delete, paste distribution)
  - the caret moves
  - adding carets (next match, split into lines, above/below, column rectangle)
  - merging carets that overlap or touch after a change
  - the 10,000 cap
  - Each operation returns the replacements (non-overlapping, applied from the end backwards) and the
    resulting carets.
  - It reads the text through `NSString` without copying it.
- **App side, in `EditorTextView`:**
  - The cursor list is an optional value: nil means single-cursor mode.
  - When it is non-nil, Texy intercepts typed text, key commands, mouse-down, copy, cut, paste and Esc.
  - All replacements for one keystroke go through `shouldChangeText` and `didChangeText`, inside one
    `beginEditing`/`endEditing` pair, so layout and notifications run once.
  - The native selection tracks the main cursor, so the system caret, scroll-to-visible and accessibility
    keep working for it.
  - Extra cursors and selections are drawn only where they intersect the dirty rect.
- **Measurement before shipping:**
  - the startup A/B gate
  - single-cursor typing latency in the 1M-row CSV, unchanged from today (`scripts/measure-perf.sh`)
  - time per keystroke with 1,000 cursors, reported

## Left to the builder

- How typing coalesces into one undo step. Texy's own undo registration and `NSTextView`'s
  multi-range `shouldChangeText` are both acceptable if they meet the undo goal above.
- The exact drawing of the extra cursors: the caret width and colour follow the theme's caret colour.
- The menu placement of the five commands, within the Edit menu.
