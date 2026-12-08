# Texy performance

Measured 2026-12-08 on a MacBook Pro (M1 Pro, 10 cores, 32 GB), macOS 27.2.1, with a Release build (Apple Silicon). The window was on a 120 Hz display.

The machine was never idle. The load average was 4–23 during these runs (other work was running), and each table gives the load average next to its numbers. Every run used a scratch `TEXY_SUPPORT_DIR`, never the real support folder.

## How to reproduce

| What | Command |
|---|---|
| Fixtures | `scripts/make-large-fixtures.sh` writes `build/fixtures/{50mb.log, 1m.csv, longline.txt, 600mb.bin.txt}`. |
| Startup | `TEXY_SUPPORT_DIR=<folder> scripts/measure-startup.sh 11`, which builds Release ad hoc and execs it directly. `--measure-startup` also prints `startup_breakdown_ms`, with the steps exec→main→didFinishLaunching→windowBuilt→frame. |
| Open, typing, scrolling, restore, memory | `scripts/measure-perf.sh <scenario> [runs]` (Release plus the `TEXY_PERF` harness in `Texy/Perf/PerfHarness.swift`, which is compiled only into this build). Scenarios: `open:<file>`, `type:<file>:<n>`, `scroll:<file>`, `hscroll:<file>`, `refuse:<file>`, `restore`, `snapshot:<file>:<png>`, `idle:<seconds>:<png>` (launch, wait, report whether the launch page is in front). |
| Instruments | `scripts/trace-perf.sh "<template>" <scenario> build/perf/<name>.trace` attaches `xctrace record` to a harness run. Traces are saved in `build/perf/`. |

What the harness measures:
- **Typing:** each `keyDown` is sent through `NSApp.sendEvent`, one every 50 ms. Each keystroke is timed from the moment it is sent to the end of that run-loop pass, after Core Animation has committed the frame. That span covers the event, deferred blocks, layout and drawing.
- **`key_cpu`:** the main thread's CPU time over the same span. Machine load does not inflate it, but wall time does.
- **Scrolling:** a 60 Hz timer drives two motions:
  - 600 frames from the top to the bottom, like dragging the scroller. This jumps about 17,000 pt per frame and is the worst case for TextKit 1's non-contiguous layout.
  - 300 frames of 40 pt steps from the middle, like a trackpad.

  For each frame, the scroll, layout, display and commit are timed, plus any lateness of the timer. The trackpad phase also reports the parts separately: `step_work` (wall time of the frame's work), `step_cpu` (main-thread CPU time of that work), `step_late` (how late the timer fired), `step_flush` (wall time of `CATransaction.flush`), `step_gap_cpu` (main-thread CPU time between frames) and `step_preempted` (involuntary context switches of the process during the frame).

## Results

### Startup (warm, direct exec, first committed frame, median of 11)

The empty and session rows are interleaved with a bare AppKit hello-world, measured the same way (one window with an `NSTextView`).

| Round (load) | Hello-world | Texy, no session | Texy, 10-tab session | Texy, active tab = 50 MB log |
|---|---|---|---|---|
| 1 (7.9) | 253 | 239 | 217 | 233 |
| 2 (9.3) | 230 | 235 | 225 | 221 |
| 3 (18.5) | 220 | 222 | 220 | 237 |
| earlier block (3.4–22.9) | 216 / 218 / 222 | 219 / 221 / 219 | 235 / 223 / 238 | 227 / 226 / 232 |

**Target < 200 ms warm: not met in absolute terms, but only because of load.** Texy matches the bare AppKit window within noise in every round. On this machine under this load, the AppKit floor itself is 215–250 ms.

Startup breakdown, Texy with no session (typical run). The second column is the same step in the hello-world.

| Step | Texy | Hello-world |
|---|---|---|
| exec → main (dyld, frameworks including Sparkle) | 8 | 6 |
| main → didFinishLaunching (AppKit) | 122–160 | 106–130 |
| didFinishLaunching → window built (settings.json, window, editor, session.json) | 44 | 36 (33 of it is creating the `NSWindow`) |
| window built → first frame | 37 | 50–68 |

Texy's own work before the first frame is about 10 ms on top of creating the `NSWindow`. Sparkle costs at most about 2 ms of dyld time.

**Signed build (Developer ID, hardened runtime, `build/signed`, interleaved, load 12–15):**
- Medians were 235/237/237 ms, against 224/219/219 ad hoc and 224/226/217 for the hello-world.
- The extra cost (about +15 ms) is all in main → didFinishLaunching. Pre-main is the same.
- Re-signing with the Developer ID but without the hardened runtime saved about 5–10 ms. That remainder is the platform's validation of a Developer ID signature; Texy can't cut it.

**Cold start:** a true cold start needs `purge` (sudo) or a reboot, so it wasn't measured here. As a proxy, the first launch of a fresh copy of the bundle (new path, so no cached signature check or dyld closure) took 566, 385 and 367 ms. A fresh copy of the hello-world took 391, 252 and 253 ms. Texy's extra pre-main on first launch (about 100–300 ms) is the first-time validation of the app and the embedded Sparkle.framework.

**Time to text after restore** (from process start until the previously active tab is in front with its text drawn; the first frame shows the empty page first):

| Session | First frame | Time to text | RSS |
|---|---|---|---|
| 10 small tabs | 211–256 | 282–293 ms | 103 MB |
| 2 tabs, active tab = 50 MB log | 217–275 | 469–521 ms | 269 MB |

### Large files (load 5–7)

| Check | Result | Target |
|---|---|---|
| Open `50mb.log` (open call → text drawn) | 197–207 ms | — |
| Open `1m.csv` (61.7 MB, 1,000,001 lines) | 229–236 ms | — |
| Encoding detection share of the 50 MB open | 8 ms (Time Profiler; `LineEnding.detect` takes 106 ms and `LineIndex` 50 ms) | — |
| RSS with `50mb.log` open | 269 MB (footprint 195 MB) | < 400 MB ✅ |
| RSS with `1m.csv` open | 311 MB (footprint 239 MB) | — |
| `longline.txt` (5 MB, one line) | opens in 750 ms; wrap forced off; horizontal scroller shown; scrolls right to x = 48,000 pt | ✅ |
| `600mb.bin.txt` | refused with an alert, no tab added | ✅ |

### Typing at the end of `1m.csv` (300 keystrokes, every 20th a Return)

| Build | Load | Wall median / p95 / p99 | Over 16 ms (wall) | CPU median / p95 / p99 / max | Over 16 ms (CPU) |
|---|---|---|---|---|---|
| Before | 5.1 | 11.8 / 18.0 / 22.2 | 23 of 300 | 8.7 / 10.4 / 12.1 / 27 | 1.5 of 300 |
| After | 6.1 | 9.9 / 15.9 / 21.2 | 13.5 of 300 | 7.1 / 8.9 / 11.2 / 22 | 1 of 300 |
| Before, mid-file | 5.0 | 16.5 / 23.0 / 30.7 | 144 of 300 | 12.8 / 15.9 / 19.0 / 25 | 11 of 300 |
| After, mid-file | 5.2 | 14.4 / 21.3 / 27.8 | 72 of 300 | 11.2 / 12.7 / 13.9 / 28 | 2 of 300 |

At the end of the file, the main thread handles a keystroke within 16 ms except for one outlier in 300. The wall-clock misses (4–5 %) come from contention on a loaded machine.

Typing mid-file in a 61 MB document costs about 11 ms of CPU per key. Almost all of it is inside AppKit (see "Left as is").

### Scrolling `50mb.log` (10.5 M pt tall)

| Motion | Frame median / p95 / p99 | Over 16.7 ms |
|---|---|---|
| Scroller drag, top to bottom (600 frames) | 7.3–7.5 / 8.6–8.8 / 9.7–25 ms | 2–8 of 600 |
| Trackpad-like 40 pt steps (300 frames) | 7.3–7.4 / 13.7–18.7 / 22–27 ms | 9–16 of 300 |
| Long line: scrolling right in 400 pt steps, before | 128 ms per frame | 120 of 120 |
| Long line: scrolling right in 400 pt steps, after | 4.0 / 10.8 / 12.5 ms | 1 of 120 |

The Animation Hitches trace (`build/perf/scroll-50mb-hitches.trace`, load 3.8) covered 896 frame updates. The median update took 7.7 ms; the 120 Hz budget is 8.3 ms. Instruments counted 91 hitches, almost all one frame (8.3 ms) long, about 6 per second. They happen during the full-speed scroller drag, and in the trackpad phase a few take 16.7 ms. At 60 Hz the median drag frame (7.3–8.2 ms) is within budget, but 2–8 of 600 drag frames still miss it; see "Known limitations".

## Fixes made during this verification

1. **Line numbers are drawn as glyph runs.** `LineNumberRulerView` now uses `CTFontDrawGlyphs` with cached digit glyphs instead of `NSString.draw`. The gutter's share of a keystroke fell from 1.3 ms to 0.3 ms. The output was checked pixel by pixel against string drawing.
2. **The text view stops resizing on every keystroke.** With non-contiguous layout, every edit shrank the view to an estimated height while the storage was still editing, then grew it back by 2 pt. Each resize redisplayed the whole visible text. `EditorTextView.setFrameSize` now defers a shrink until after the edit, and the dirty rect per keystroke went from the full screen to one line.
3. **Current-line highlight while editing.** The highlight no longer invalidates (and lays out) the whole visible rect during an edit. It moves once the edit is done.
4. **Long lines.** For line fragments of more than 4,096 glyphs, `EditorLayoutManager` draws only the glyphs under the area being drawn. The index is estimated from the average advance and corrected with `location(forGlyphAt:)`. Horizontal scrolling of a 5 MB line went from 128 ms to 4 ms per frame. The partial path is used only when it is provably equivalent: a fragment that holds right-to-left text (laid out in visual order, so x positions don't increase with the glyph index) is drawn whole, and so is any fragment where the estimated glyph range doesn't cover the area being drawn. A render comparison against a plain `NSLayoutManager` (about 200 x offsets along 20,000–60,000-character lines of ASCII, CJK, Hebrew, Arabic, Hebrew/Latin, Arabic/Latin, emoji with combining marks, tabs, and Latin with one RLM) found no pixel differences.
5. **settings.json and keybindings.json size guard.** A config file over 1 MB is refused unread. The message is "settings.json: The file is too large (over 1 MB), so it wasn't read." The size is that of the file a symlink points to. A file of exactly 1 MB is still read. The last good settings (the defaults, at launch) stay in effect, and the file is never overwritten: a settings change is refused with "settings.json is too large (over 1 MB), so it wasn't read and the change wasn't saved. Make the file smaller to save changes."
6. **Very long right-to-left lines are not displayed.** TextKit 1 lays out a long right-to-left line in time that grows faster than its length, all on the main thread. Before this fix, opening a single 2.6-million-character Hebrew line had not finished after 5.5 minutes, and session restore repeated the hang at every launch, because `session.json` still named that tab as active. Measured with `scripts/measure-perf.sh open:<file>` (Release, wrap off, which `LongLines.limit` forces for such lines; one line, words of 2–8 letters, load 6–10). `open_ms` runs from the open call until the text is drawn:

   | Line length (characters) | Latin | Latin and Arabic words alternating | Hebrew | Arabic |
   |---|---|---|---|---|
   | 10,000 | | | 146–151 ms | 139–145 ms |
   | 20,000 | | | 295–315 ms | 312–315 ms |
   | 30,000 | | | 528–550 ms | 550–561 ms |
   | 40,000 | | | 900–913 ms | 900–916 ms |
   | 50,000 | 50 ms | 162 ms | 1,336–1,378 ms | 1,342–1,378 ms |
   | 100,000 | 76 ms | 282 ms | 6,165–6,333 ms | 6,098–6,407 ms |
   | 250,000 | 106 ms | 536 ms | 53,110 ms | |
   | 500,000 | 146 ms | 980 ms | over 120 s (stopped) | |
   | 1,000,000 | 219 ms | 1,885 ms | not run | |

   Pure right-to-left text is the slow case, and its cost grows faster than its length. The limit is therefore `LongLines.rightToLeftLimit` = 40,000 UTF-16 units, the largest measured length under about 1 s. A text with a line longer than that which holds right-to-left text (`LongLines.overlongRightToLeftLine`, using `TextDirection.containsRightToLeft`; a long left-to-right line with right-to-left text only on other lines doesn't count) never reaches a layout manager. The check runs where the text is read, off the main thread for large files, before the text goes near an editor (an editor attached to the storage lays the line out as soon as the text is installed: checking after the install still hung). Text without right-to-left characters costs only a UTF-8 scan, about 7 ms per 50 MB; median open times against the previous build, 3 interleaved runs each: `50mb.log` 194.5 → 200.5 ms, `1m.csv` 224.1 → 231.1 ms, `longline.txt` 749.0 → 746.7 ms. In the editor's place the tab says "This file has a right-to-left line of 2,600,000 characters, which macOS can't lay out quickly. Texy won't display it." The status bar says the same. The text is kept, saved and backed up as usual, and a restored unsaved one keeps its buffer (`keepBuffers`). The 2.6-million-character file now shows that notice 70–82 ms after the open call. A 40,000-character Hebrew line is still displayed (446–484 ms), and 40,001 characters gets the notice (26–57 ms).

   **Restore-loop breaker.** Just before the launch page gives way to the restored tab, Texy writes an empty `restoring` file in the support folder. It removes the file 3 s after the switch (once the main thread is back) or at a normal quit. If the file is there at launch (one `stat` before the first frame), the launch page stays in front, the tabs are listed but not opened, and the status bar says "Texy didn't finish restoring last time; your tabs are listed but not opened."

## Left as is

- **Mid-file typing in a 61 MB document:** about 11 ms of CPU per key. `-[NSTextView setSelectedRanges:]` → `updateInsertionPointState` → `glyphIndexForCharacterAtIndex:` regenerates glyphs and re-fixes font attributes (`fixFontAttributeInRange:`) around the edit. That is about 3 ms per key, inside AppKit.
- **Scrolling:** non-contiguous layout re-estimates the document height as new regions are laid out. Each estimate resizes the view and adds another pass to make the visible area's layout complete (about 28 % of scroll time).

## Known limitations (deferred to v1.1)

- **Full-speed scrolling of huge files on a 120 Hz (ProMotion) display drops frames.** Dragging the scroller from top to bottom of `50mb.log` produces about 6 one-frame (8.3 ms) hitches per second; the median frame update (7.7 ms) is right at the 8.3 ms budget. About 28 % of that time is TextKit 1's non-contiguous layout re-estimating the document height: each new estimate resizes the text view, and the resize forces another pass to complete the visible area's layout. The fix is a document height that stays stable while scrolling (for example a height computed from the line index rather than from layout estimates). That replaces how TextKit 1 sizes the view, so it is a design change, not a tuning step, and is deferred. Ordinary scrolling in ordinary files is not affected.
- **Trackpad-like scrolling in huge files misses some 60 Hz frames on a busy machine.** In the 40 pt step phase on `50mb.log`, 7–35 of 300 frames took longer than 16.7 ms (p99 20–41 ms) at load averages of 4–10. These misses are not main-thread work: the main thread's CPU time per step frame never exceeded 10 ms (median 2.8–4.4 ms, p99 5.9–7.6 ms), and its CPU time between frames never exceeded 0.8 ms, so nothing in Texy delays the timer. The extra wall time is spent off the CPU: the process saw a median of 16–18 involuntary context switches per frame (p99 59–76), and in 17 of the 28 frames whose work took over 16.7 ms, `CATransaction.flush` alone took over 16.7 ms. A fully idle machine was not available for this measurement, so the miss rate on an idle machine is unmeasured.
