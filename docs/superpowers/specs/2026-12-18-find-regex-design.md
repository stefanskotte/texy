# Find and replace with regular expressions

## Intent

The owner asked for regular expressions in find/replace, disabled by default, in a dialect close to
or the same as Sublime Text's, with no cost at launch ("load when you needed the find/replace only").

## Approaches

- **Texy's own find bar (chosen).** AppKit's NSTextFinder bar has no regex mode and no supported way
  to add one, so Texy draws its own bar with the same commands and keys.
- A separate "Find with Regular Expression…" panel beside the stock bar: cheaper, but two find tools
  that behave differently. Rejected.

## Design

- `TexyCore/Find/FindPattern.swift`: compiling, matching, navigation and replacement, pure and tested.
  It uses ICU (`NSRegularExpression`) with Sublime's behaviour added: `^`/`$` per line, `\<` `\>`,
  and Boost-style replacement templates (`$1 \1 ${n} ${name} $+{name} $& $0 \n \t \U \L \E \u \l`).
  Literal mode takes the query and the replacement as typed.
- `Texy/Editor/FindBar.swift`: one bar per window, created on the first find command. It sits along
  the top of the editor container and moves with tab switches. Regex and case toggles (⌥⌘R, ⌥⌘C) are
  kept in UserDefaults, which are read on first use. Matches are highlighted in the visible text with
  temporary attributes. Above 300k UTF-16 units, the search runs off the main thread on a copy.
  Replace and Replace All are one undo step each.
- Keys: ⌘F, ⌘⌥F, ⌘G, ⌘⇧G and ⌘E as before. Return / ⇧Return step through matches, ⌥Return makes
  a cursor on every match, ⌥Return in the replace field replaces all, and Esc closes the bar. With
  the bar open, ⌘D and ⌃⌘G use its matches.
- At launch the only change is `usesFindBar = false` on each editor; no find code runs.
