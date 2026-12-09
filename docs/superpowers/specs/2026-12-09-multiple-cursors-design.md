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

## Measured

2026-12-09, this Mac (Release builds, ad-hoc signed; temporary `TEXY_SUPPORT_DIR`). Base is 3318f9e (main
before this feature), head is feat/multicursor. Base and head were run alternately; the 1-minute
`vm.loadavg` is given for each block. Fixture: `build/fixtures/1m.csv` (1M rows, 61.7M UTF-16 units).

- **Startup** (`scripts/measure-startup.sh 10`, direct exec, empty support folder; 3 rounds × 10 runs,
  median per round): base 228 / 226 / 266 ms, head 227 / 224 / 228 ms (load 3.4–11.4). Median of the
  rounds: base 228 ms, head 227 ms. **Pass** (head ≤ base + 10 ms).
- **Single-cursor typing** (`scripts/measure-perf.sh type:<1M CSV>:200 5`, caret at the end; 3 rounds,
  15 runs per side, the last round head first): median of the per-run medians, base 10.3 ms, head 10.7 ms
  (+3.9%); main-thread CPU per key, base 7.2 ms, head 7.3 ms (+1.4%). Rounds: base 10.3 / 10.4 / 10.2,
  head 10.7 / 11.1 / 9.6 (load 2.4–11.8). **Pass** (within 10%).
- **Multi-cursor typing** (`scripts/measure-perf.sh multitype:<1M CSV>:<cursors>:100 3`; carets at the
  starts of the first lines; median of 3 runs; load 3.3–5.0):

  | Carets | Per key (median) | Max | Main-thread CPU per key |
  |---|---|---|---|
  | 1 (single-cursor mode, line 1; control) | 19.3 ms | | 13.9 ms |
  | 2 adjacent | 20.4 ms | | 14.5 ms |
  | 2 spread (first and last line, `spread`) | 21.7 ms | 35.6–58.4 ms | 17.4 ms |
  | 10 | 22.6 ms | 38.5–49.3 ms | 17.0 ms |
  | 1,000 | 28.7 ms | 51.7–77.1 ms | 27.7 ms |

  1,000 carets are under the 50 ms per key limit. Typing at the start of this file costs about twice as
  much as typing at its end even with one caret in single-cursor mode (19.3 ms against 10.7 ms): every
  edit there shifts the million line starts after it and the layout behind it. Against that control, the
  spread pair (one storage edit whose edited range covers the whole file) costs 1.12×, and 2 adjacent
  carets 1.06×. Invalidating the union range is not a measurable cost, so the edit stays one
  `beginEditing`/`endEditing` pair.
