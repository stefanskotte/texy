# Texy — Design

> *Texy — because it is.*

Date: 2026-12-05
Status: Approved 2026-12-05

## 1. Intent

Texy is a macOS-only plain-text editor where **performance comes before everything else**. It should feel as instant as Sublime Text: it launches immediately, switches tabs at once, and never makes you wait on a big file. It does text and nothing else. There is no rich text and no formatting.

What sets it apart is a built-in **agent bar**. The user types an instruction in plain language, such as "make this a CSV", "split these fields on `;`" or "remove excess whitespace", and Claude rewrites the open text in place. Claude is the first provider. The design keeps the provider swappable so other agents can be added later.

## 2. Goals

1. **Instant startup.** Target: a usable window with the restored session in **under 200 ms** from a warm launch on Apple Silicon (cold launch under 400 ms).
2. **Tabs.** Many documents open in one window, with a lightweight tab bar.
3. **Hot exit / session restore.** Open tabs, including **unsaved and never-saved buffers**, survive quitting, crashes and reboots, and come back exactly as they were: text, cursor and selection, scroll position, tab order and active tab.
4. **Every hotkey configurable**, via a JSON file.
5. **Drag and drop** text files onto the window, the tab bar or the Dock icon to open them.
6. **Encodings:** general automatic detection on open across all common encodings (Unicode, Windows code pages, ISO-8859, CJK), plus manual switching ("Reopen with encoding" / "Save with encoding").
7. **Agent bar.** A contextual instruction transforms the selection, or the whole document, through Claude using the user's API key.

## 3. Non-goals (version 1)

- Rich text, fonts per range, any formatting toolbar.
- Syntax highlighting, language servers, autocomplete.
- Plugins or a scripting API.
- Split panes and multiple windows. One main window is enough for v1, though the architecture should not rule out more windows later.
- A command palette. Not planned as a primary way to work; everyday actions (find, replace, tabs, save) use classic menus and shortcuts.
- Windows or Linux support.
- Sync, cloud, collaboration.

## 4. Anti-goals (failure even if it works)

- Startup that visibly lags: a spinner, a blank window, a white flash.
- Typing latency or dropped keystrokes on large files (for example a 50 MB log or a 1-million-line CSV).
- Losing user text in any situation: crash, force quit, power loss, a failed agent call.
- An agent edit that cannot be undone in one ⌘Z.
- Silently corrupting a file by saving it in a different encoding or with different line endings than it was opened with.
- Feeling like a web app (Electron, webviews, SwiftUI-driven layout jank).

## 5. Constraints

- **Platform:** macOS only. Minimum version **macOS 14 (Sonoma)** (builder's call; nothing here needs newer APIs).
- **Language/toolkit:** Swift and AppKit. C++ was permitted where needed. It isn't needed, because NSTextView is native compiled code and handles large files well when configured correctly. Reach for C/C++ only if profiling shows a hot path that Swift can't make fast enough.
- **No SwiftUI, no storyboards or nibs** in the launch path. The UI is built in code.
- **Minimal dependencies.** Ideally none outside Apple frameworks. The Claude API is called directly over `URLSession` with server-sent events (SSE) streaming; no SDK is needed.
- **Claude access:** the Anthropic API with the user's API key, stored in the macOS **Keychain**.

## 6. Approaches considered

| Approach | Trade-offs | Verdict |
|---|---|---|
| **Swift + AppKit + NSTextView (TextKit 1)** | Fastest route to a native, instant-launching editor. Input methods, accessibility, undo, find and spellcheck come free. TextKit 1 with non-contiguous layout is proven on big files. Ceiling: very large files (hundreds of MB) and extremely long lines are weaker than a custom engine. | **Chosen** |
| C++ custom text engine with Core Text / Metal rendering, Objective-C++ glue | Sublime-class performance on enormous files. Months of work for cursor, IME, selection, accessibility and undo. High risk of feeling non-native. | Rejected for v1. Revisit only if profiling shows a hard wall |
| Rust/GPU editor, Tauri, Electron | Cross-platform, which isn't needed. Webview options can't meet the startup goal. | Rejected |

**TextKit 1 vs TextKit 2:** use **TextKit 1** (`NSLayoutManager`) with `allowsNonContiguousLayout = true`. TextKit 2 still shows scrolling and layout regressions on very large plain-text documents. Isolate the choice behind the editor view so it can be swapped.

## 7. The design

### 7.1 App structure

- `main.swift` builds `NSApplication` by hand with an `AppDelegate`. There is no `@main` storyboard app.
- One `MainWindowController` holds:
  - **TabBarView**: a custom, layer-backed view, drawn cheaply. Tabs show title, dirty dot, close button and middle-click close. Tabs can be reordered by dragging. Tabs overflow by scrolling.
  - **EditorContainer**: holds one `NSScrollView` + `NSTextView` per *open* tab. Inactive tabs keep their `NSTextStorage` but can drop their view or layout manager when memory is under pressure (builder's call).
  - **AgentBar**: hidden by default, slides in above or below the editor (see 7.6).
  - **StatusBar** (thin): line:column, selection length, encoding, line endings, agent status. Clicking encoding or line endings opens a menu to change them.
- **Classic find/replace**, like any standard Mac app, via `NSTextView`'s find bar (`usesFindBar = true`, incremental search on): ⌘F Find, ⌥⌘F Find & Replace, ⌘G / ⇧⌘G Find Next/Previous, ⌘E Use Selection for Find, ⌘J Jump to Selection, all in the Edit → Find menu and all rebindable. Regex and case toggles in the bar.
- **Line numbers** in a custom ruler view that only draws visible lines.
- Defaults: monospaced system font (`SF Mono`), size configurable; soft wrap **off** by default and toggleable; **no** automatic substitutions (smart quotes, dashes, spelling autocorrect, text replacement all off).

### 7.2 Startup budget

Order of work on launch:

1. Create the window and its first frame **before** reading anything except `session.json` and `settings.json` (small; needed so the first frame has the right font, theme and reopen setting). The first frame shows an **empty, focused editor page**, so the user can start typing immediately; the tab strip can already show the restored tabs' titles (from `session.json`), but **no buffer text is read before the first frame**, not even the active tab's. *(User requirement, 2026-12-08.)*
2. After the first frame, restored tabs load in the background, the previously active tab first. When it is ready: if the user has not touched the empty page yet (no keystroke, click or paste), Texy switches to it and drops the empty page; if they have, the empty page stays active and the restored tabs simply fill in. An empty, never-edited page is never saved into the session. Other tabs load lazily on first activation, or in that background pass. *(My call on the switch rule.)*
3. Read settings and keybindings: small JSON files, parsed on the main thread is fine; if the files are missing, use built-in defaults.
4. Never touch the Keychain, the network, or the font panel during launch.

Measure with `os_signpost` from process start to first frame; add a `--measure-startup` debug flag that logs the timing.

### 7.3 Session and hot exit

Storage: `~/Library/Application Support/Texy/`

```
session.json          # ordered tab list + active tab + window frame
buffers/<uuid>.txt    # UTF-8 snapshot of each tab whose content differs from disk (or never saved)
settings.json
keybindings.json
```

`session.json` per tab: `id` (uuid), `filePath` (nullable), `untitledName`, `isDirty`, `encoding`, `lineEnding`, `hasBOM`, `selectedRange`, `scrollOffset`, `diskModDate` + `diskSize` at last load/save (to detect external changes).

Rules:

- **Debounced autosave** of a dirty buffer to `buffers/<uuid>.txt` **1 second** after the last edit, written atomically (temp file + rename) on a background queue. Snapshot the string on the main thread; the write happens off it.
- On **quit**: write every dirty buffer and `session.json` synchronously, then exit **without** "Save changes?" dialogs. That is the point of hot exit.
- On **closing a tab** with unsaved changes: ask Save / Don't Save / Cancel. Closing a tab is a deliberate act, unlike quitting.
- On **launch**: restore tabs. If a file on disk changed since `diskModDate` and the tab is **clean**, reload silently; if the tab is **dirty**, keep the user's buffer and show a non-modal banner: "File changed on disk: Reload / Keep mine".
- Buffers are stored as UTF-8 regardless of the file's encoding; the original encoding is recorded so save writes the right bytes.
- Delete `buffers/<uuid>.txt` when a tab becomes clean or is closed.
- `applicationShouldTerminateAfterLastWindowClosed` → **false** (the Mac convention for editors; builder's call).

### 7.4 Encodings and line endings

**Detection on open** (in this order):

1. **BOM:** `EF BB BF` → UTF-8 (BOM); `FF FE` → UTF-16 LE; `FE FF` → UTF-16 BE. (UTF-32 BOMs: detect and support, cheap to add.)
2. **UTF-16 without BOM:** in the first 4 KB, if ≥ 30% of even-indexed or odd-indexed bytes are `0x00` and the other half aren't, pick LE or BE accordingly.
3. **Valid UTF-8:** strict validation of the whole file (fast; can stop early on the first invalid sequence). Pure ASCII counts as UTF-8.
4. **Everything else: general statistical detection.** Use Foundation's built-in detector, `NSString.stringEncoding(for:encodingOptions:convertedString:usedLossyConversion:)` (public API since macOS 10.10). Pass `.suggestedEncodingsKey` with the common legacy encodings: Windows-1250–1258, ISO-8859-1…16, KOI8-R/U, Mac Roman, Shift_JIS, EUC-JP, ISO-2022-JP, GB18030, Big5, EUC-KR. Rank them by the user's preferred system languages, and set `.allowLossyKey = false` so only clean decodings win. The examples the user cared about (Windows-1251, UTF-16) are cases this must cover, **not** a closed list: detection is meant to be general. Wrap the detector in an `EncodingDetector` type so it can be swapped for a different engine (for example ICU's `ucsdet`) if the fixtures show weak spots.
5. Never fail to open: as a last resort decode as the fallback encoding, which can always decode any byte. Show the chosen encoding in the status bar.

**Manual switching** (status bar menu and the File menu):

- **Reopen with encoding…**: re-decode the file's bytes from disk. If the tab is dirty, warn first that unsaved changes will be lost. The undo stack resets.
- **Save with encoding…**: change the encoding used on next save. If the text contains characters the target encoding cannot represent, refuse and say which character and line, rather than writing `?`.

Supported list in v1: **every encoding Foundation supports** (`CFStringGetListOfAvailableEncodings`). The menu shows a short "common" section first (UTF-8, UTF-8 with BOM, UTF-16 LE/BE, Windows-1252, Windows-1251, ISO-8859-1, Shift_JIS, GB18030), followed by "More…" listing the rest grouped by script.

**Line endings:** detect LF / CRLF / CR. If the file uses **one** style consistently: normalize to LF in memory and restore that style on save. If the file is **mixed**: do *not* normalize. Keep the text byte-exact (NSTextView handles CR/CRLF), show "Mixed" in the status bar, and only convert when the user explicitly picks an ending from the status bar menu. *(My call, from the builder check.)*

**Binary files:** if detection finds many NUL bytes that don't fit the UTF-16 pattern, show "This looks like a binary file. Open anyway?" rather than loading it.

### 7.5 Keybindings and settings

`keybindings.json`, Sublime-like:

```json
[
  { "keys": "cmd+k",         "command": "agent.open" },
  { "keys": "cmd+shift+d",   "command": "line.duplicate" },
  { "keys": "cmd+alt+right", "command": "tab.next" }
]
```

- Every user-facing action is a **named command** in a central `CommandRegistry` (`tab.new`, `tab.close`, `tab.next`, `tab.prev`, `tab.goto.1…9`, `file.open`, `file.save`, `file.saveAs`, `file.reopenWithEncoding`, `view.toggleWrap`, `view.fontBigger`, `view.fontSmaller`, `line.duplicate`, `line.delete`, `line.moveUp/Down`, `agent.open`, `agent.cancel`, `agent.repeatLast`, …). Menus are built from the same registry, so menu shortcuts always show the current binding.
- User bindings **override** the defaults that ship with the app; `"command": null` removes a default binding.
- Each command has a human-readable title (used for menus now, and a command palette later).
- No command palette in v1 (user decision): fast work goes through classic menus and shortcuts. The registry keeps titles so one could be added later without changes.
- Chords (`cmd+k cmd+u`) are **out of scope for v1** (builder's call); single combinations only.
- Watch both files with a `DispatchSource` file watcher; reload on save; if a JSON file is invalid, keep the last good config and show the parse error in the status bar.
- The Settings window (7.5b) is the main way to edit both; **Open settings.json / keybindings.json** menu items also open the raw files as tabs in Texy.

`settings.json` keys (v1): `fontName`, `fontSize`, `tabSize`, `insertSpaces`, `wordWrap`, `showLineNumbers`, `fallbackEncoding`, `defaultEncoding` (for new files, default UTF-8), `defaultLineEnding` (LF), `theme` (`"system" | "light" | "dark"`), `agent.model`, `agent.maxTokens`, `agent.systemPromptExtra`.

### 7.5b Settings window

A proper **Settings window** (Texy → Settings…, ⌘,) manages everything. The JSON files stay the single source of truth: the window reads them and writes them, and hand edits to the files show up in the window. Built in AppKit (`NSTabViewController`, toolbar style), **created lazily on first open, never in the launch path**.

Panes:

- **General:** reopen session on launch (on by default; when off, clean file tabs are not reopened, but unsaved and untitled tabs are always restored, since unsaved text is never dropped silently), default encoding and line ending for new files, fallback encoding.
- **Editor:** font and size (font panel), tab size, spaces vs tabs, word wrap, line numbers.
- **Themes:** System / Light / Dark, plus a small set of built-in color themes (background, text, selection, caret, line-number colors) with a live preview. Themes are JSON files in `~/Library/Application Support/Texy/themes/` so users can add their own. Switching theme applies immediately to all tabs.
- **Key Bindings:** a searchable table of every command (title, current shortcut, default). Click a row and press keys to record a new shortcut; conflicts are flagged and you can reassign or cancel. "Reset to default" per row and for all. Writes `keybindings.json` (only the differences from defaults).
- **Agent:** provider (Claude only in v1), API key field (shows only that a key is stored, with Replace / Remove; reads and writes the Keychain, never the JSON), "Test connection" button, model picker, optional extra system prompt.
- **Updates:** "Automatically check for updates" toggle, "Automatically download and install" toggle, "Check Now" button, current version and last-check time. These drive Sparkle's settings.

### 7.6 Agent bar

**Flow:**

1. ⌘K (configurable) opens a one-line text field. ↑/↓ steps through recent instructions (kept in history, last 50).
2. **Context:** the selection if there is one, else the whole document.
3. On Enter: send the request to the Anthropic Messages API with `stream: true`.
4. The status bar shows "Thinking…" with Esc to cancel. The editor stays editable, but the target range is marked read-only for the duration, so the user can't edit text the result is about to replace. (Builder's call: alternatively lock the whole buffer.)
5. **Streaming is shown in a preview, not written into the document.** Tokens stream into a read-only overlay drawn over the target range, so the user sees progress. The document itself is untouched until the response completes successfully. Then the result replaces the target range **as a single undo group**: one ⌘Z restores the original exactly. Because the buffer never holds half-transformed text, autosave and a crash mid-stream can only ever persist the original. *(My call, from the builder check.)*
6. If the stream errors or is cancelled half-way, roll back to the original text. Never leave a half-transformed document.

**Prompt shape:**

- System prompt (built in, plus optional `agent.systemPromptExtra`): "You transform plain text. You receive the text and an instruction. Output **only** the transformed text: no explanations, no code fences, no preamble. Preserve everything the instruction doesn't ask you to change."
- User message: instruction plus the text in a delimited block, along with light metadata: file name, extension, whether the text is a selection or the whole document, line count.
- Defensive post-processing: strip a single wrapping ```` ``` ```` fence if the model adds one anyway.

**Model and limits:**

- Default model **`claude-haiku-5-5`** for speed; configurable (`claude-sonnet-5-5`, `claude-opus-5-5`). Model IDs are not hard-coded anywhere else.
- **Size limit (v1, decided):** the reply is roughly as long as the input, so the binding limit is the model's **output** budget, not its input window. Before sending, estimate tokens (~4 characters per token) and refuse anything whose estimated output would exceed `agent.maxTokens`, with a clear message: "Too large for the agent (≈N KB). Select a smaller range." `agent.maxTokens` defaults to the model's maximum output (looked up per model in a small table, not scattered through the code). No chunking.
- **Next version, decided direction ("transform recipes"):** for inputs over the limit, Claude returns a *recipe* rather than the text: a small, declarative, non-Turing-complete set of operations Texy runs locally (regex replace, split/join fields, trim, dedupe, sort, column select/reorder). Texy shows the recipe and a preview on the first N lines before applying it to the whole file. v1 does not build this, but it must not block it: `AgentProvider` and the agent bar keep "get text back" and "apply result" as separate steps so a recipe path can slot in.
- Show `stop_reason == "max_tokens"` as a warning and **roll back** (truncated output = data loss).

**API key:**

- First ⌘K with no key → a small sheet asking for the key, stored in the Keychain (service `dk.enhance-it.texy.anthropic`). A command `agent.setApiKey` replaces it.
- Never write the key to `settings.json`, logs or crash reports.

**Provider abstraction:**

```swift
protocol AgentProvider {
    var id: String { get }
    func transform(text: String, instruction: String, context: AgentContext)
        -> AsyncThrowingStream<String, Error>   // text deltas
}
```

`ClaudeProvider` is the only implementation in v1. The bar and the undo logic know nothing Claude-specific.

**Privacy:** the agent only sends text when the user presses Enter in the bar. Nothing is sent in the background.

### 7.7 Drag and drop and opening files

- Accept file URLs dropped on the editor, the tab bar or an empty window → open each in a new tab. If the file is already open, switch to its tab instead.
- Dock icon drop and `open -a Texy file.txt` → `application(_:open:)`.
- Register as an editor (role Editor, rank Alternate) for `public.plain-text`, `public.source-code`, `public.comma-separated-values-text`, `public.json`, `public.log`, `public.data` (so any file can be opened via "Open With").
- A small `texy` CLI shim (a script that calls `open -a Texy "$@"`) is a nice-to-have, not v1-critical.

### 7.8 Large-file behavior

- Files up to **~100 MB** must open and scroll smoothly; test with a 50 MB log and a 1M-row CSV.
- Load and decode off the main thread for files over ~2 MB, showing the tab immediately with a thin progress indicator; first screen appears when the text is ready.
- For lines over ~10,000 characters, force soft wrap off and turn off non-essential layout features (TextKit 1's weak spot).
- Files over ~500 MB: offer to open read-only, or refuse with a clear message (builder's call on the exact threshold).
- Autosave of very large dirty buffers: same debounce, but never on the main thread and never more than one write in flight per buffer.

## 8. Testing and verification

- **Unit tests** (XCTest or Swift Testing): encoding detection, with a fixture corpus of UTF-8, UTF-8 BOM, UTF-16 LE/BE with and without BOM, Windows-1251 Russian, Windows-1252 Western (including Danish æøå), Windows-1250 Central European, KOI8-R, Shift_JIS, GB18030, Big5, EUC-KR, ISO-8859-7 Greek, and binary files; line-ending detection and round-trip; byte-exact save round trips; session serialize/restore; keybinding parsing and overriding; agent output post-processing (fence stripping); rollback on error, cancel or `max_tokens`.
- **Agent provider tests** against a mock `URLProtocol` that replays recorded SSE streams; no real API calls in tests.
- **Performance checks**, scripted where possible: startup-to-first-frame signpost; opening a 50 MB file; typing latency on a 1M-line file.
- **Manual crash test:** type into an untitled tab, wait 2 s, `kill -9` Texy, relaunch → text is there.

## 9. Build and packaging

Self-distributed, notarized, **not sandboxed**: the same setup as the user's other apps (Marky, Minibro in `~/Devel/`). Follow Marky's setup as the template:

- **XcodeGen** `project.yml` → `Texy.xcodeproj`. Bundle ID **`dk.enhance-it.texy`**, deployment target macOS 14.0, team `3WT5WSV6B5`, manual signing, hardened runtime on, dead code stripping on. Debug builds are ad-hoc signed (`-`); Release is signed with the Developer ID Application identity and `--timestamp`.
- **Entitlements:** `com.apple.security.app-sandbox = false`. Outbound network needs no entitlement outside the sandbox. Keychain access is via the login keychain, with no keychain-access-groups needed.
- **`scripts/release.sh`** (modeled on Marky's): xcodegen → Release build → sign inside-out → verify (Developer ID, hardened runtime, timestamp, no `get-task-allow`) → notarize with `notarytool` using keychain profile `minibro-notary` (override with `NOTARY_PROFILE`) → staple → Gatekeeper check → DMG `build/release/Texy-<version>.dmg`, itself signed, notarized and stapled. Flags `--install`, `--skip-notarize`.
- **Updates via Sparkle 2** with an `appcast.xml` on GitHub, and `scripts/publish-release.sh` modeled on Marky's (EdDSA key in the login Keychain, account `texy`). User-approved, on the condition that **load time is unaffected**:
  - The updater (`SPUStandardUpdaterController` or equivalent) is created only *after* the first frame has been drawn and the session restored, from a low-priority deferred task (for example a couple of seconds after launch).
  - The startup signpost must show no measurable cost from Sparkle. If simply linking `Sparkle.framework` shows up in dyld time (more than ~5 ms), load it lazily at runtime (`Bundle(path:).load()` + `NSClassFromString`) instead of linking it at launch.
  - The update check itself never blocks the UI and never shows anything at launch except Sparkle's own non-modal prompt when an update exists.
- `MARKETING_VERSION` starts at `0.1.0`; `CURRENT_PROJECT_VERSION` = `$(MARKETING_VERSION)` (Sparkle compares it).
- App icon and the slogan in the About panel: "Texy — because it is."

## 10. Left to the builder

Everything marked "builder's call" above, plus: the internal module layout, the exact tab bar drawing, the colors of the light/dark themes (follow the system appearance by default), the default keybinding set (Sublime-like defaults are a good starting point), and how encoding detection is tuned, provided the fixtures pass.
