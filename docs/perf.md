# Texy performance

Measured 2026-12-08 on a MacBook Pro (M1 Pro, 10 cores, 32 GB), macOS 27.2.1, with a Release build (Apple Silicon). The window was on a 120 Hz display.

The machine was never idle. The load average was 4–23 during these runs (other work was running), and each table gives the load average next to its numbers. Every run used a scratch `TEXY_SUPPORT_DIR`, never the real support folder.

## How to reproduce

| What | Command |
|---|---|
| Fixtures | `scripts/make-large-fixtures.sh` writes `build/fixtures/{50mb.log, 1m.csv, longline.txt, 600mb.bin.txt}`. |
| Startup | `TEXY_SUPPORT_DIR=<folder> scripts/measure-startup.sh 11`, which builds Release ad hoc and execs it directly. `--measure-startup` also prints `startup_breakdown_ms`, with the steps exec→main→didFinishLaunching→windowBuilt→frame. |
| Open, typing, scrolling, restore, memory | `scripts/measure-perf.sh <scenario> [runs]` (Release plus the `TEXY_PERF` harness in `Texy/Perf/PerfHarness.swift`, which is compiled only into this build). Scenarios: `open:<file>`, `type:<file>:<n>`, `scroll:<file>`, `hscroll:<file>`, `refuse:<file>`, `restore`, `snapshot:<file>:<png>`. |
| Instruments | `scripts/trace-perf.sh "<template>" <scenario> build/perf/<name>.trace` attaches `xctrace record` to a harness run. Traces are saved in `build/perf/`. |

What the harness measures:
- **Typing:** each `keyDown` is sent through `NSApp.sendEvent`, one every 50 ms. Each keystroke is timed from the moment it is sent to the end of that run-loop pass, after Core Animation has committed the frame. That span covers the event, deferred blocks, layout and drawing.
- **`key_cpu`:** the main thread's CPU time over the same span. Machine load does not inflate it, but wall time does.
- **Scrolling:** a 60 Hz timer drives two motions:
  - 600 frames from the top to the bottom, like dragging the scroller. This jumps about 17,000 pt per frame and is the worst case for TextKit 1's non-contiguous layout.
  - 300 frames of 40 pt steps from the middle, like a trackpad.

  For each frame, the scroll, layout, display and commit are timed, plus any lateness of the timer.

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

The Animation Hitches trace (`build/perf/scroll-50mb-hitches.trace`, load 3.8) covered 896 frame updates. The median update took 7.7 ms; the 120 Hz budget is 8.3 ms. Instruments counted 91 hitches, almost all one frame (8.3 ms) long, about 6 per second. They happen during the full-speed scroller drag, and in the trackpad phase a few take 16.7 ms. At 60 Hz the drag stays within budget. See the concerns in the Task 17 report.

## Fixes made in Task 17

1. **Line numbers are drawn as glyph runs.** `LineNumberRulerView` now uses `CTFontDrawGlyphs` with cached digit glyphs instead of `NSString.draw`. The gutter's share of a keystroke fell from 1.3 ms to 0.3 ms. The output was checked pixel by pixel against string drawing.
2. **The text view stops resizing on every keystroke.** With non-contiguous layout, every edit shrank the view to an estimated height while the storage was still editing, then grew it back by 2 pt. Each resize redisplayed the whole visible text. `EditorTextView.setFrameSize` now defers a shrink until after the edit, and the dirty rect per keystroke went from the full screen to one line.
3. **Current-line highlight while editing.** The highlight no longer invalidates (and lays out) the whole visible rect during an edit. It moves once the edit is done.
4. **Long lines.** For line fragments of more than 4,096 glyphs, `EditorLayoutManager` draws only the glyphs under the area being drawn. The index is estimated from the average advance and corrected with `location(forGlyphAt:)`. Horizontal scrolling of a 5 MB line went from 128 ms to 4 ms per frame, and the drawing is byte-identical.
5. **settings.json and keybindings.json size guard.** A config file over 1 MB is refused unread. The message is "settings.json: The file is too large (over 1 MB), so it wasn't read." The last good settings (the defaults, at launch) stay in effect, and the file is never overwritten.

## Left as is (evidence in the Task 17 report)

- **Mid-file typing in a 61 MB document:** about 11 ms of CPU per key. `-[NSTextView setSelectedRanges:]` → `updateInsertionPointState` → `glyphIndexForCharacterAtIndex:` regenerates glyphs and re-fixes font attributes (`fixFontAttributeInRange:`) around the edit. That is about 3 ms per key, inside AppKit.
- **Scrolling:** non-contiguous layout re-estimates the document height as new regions are laid out. Each estimate resizes the view and adds another pass to make the visible area's layout complete (about 28 % of scroll time).
