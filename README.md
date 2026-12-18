<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Texy app icon">
</p>

<h1 align="center">Texy</h1>

<p align="center">A plain-text editor for macOS, built for performance. Native Swift and AppKit, with an optional Claude agent bar.</p>

## Built for speed

- **Starts in about 0.2 s.** The window and an empty, focused page appear before anything else is read. Your previous tabs fill in right after.
- **Opens a 50 MB log in about 0.2 s,** and a million-row CSV (62 MB) in about the same time.
- **Stays responsive while you type in a million-row CSV.** A keystroke typically takes 10–15 ms, within one frame at 60 Hz.

Measured on an M1 Pro MacBook Pro with a Release build. See [docs/perf.md](docs/perf.md) for the method, the full numbers and the known limits.

## Features

**Tabs with hot exit.** Open as many files as you like in one window. Quit at any time: every tab, saved or not, is back with its text, cursor and scroll position at the next launch. Untitled drafts are kept too.

![Texy with several tabs open, including an unsaved Untitled tab](docs/images/tabs.png)

**Large files.** Logs and CSVs of tens of megabytes open in a fraction of a second, with line numbers. Loading happens off the main thread, and a single line megabytes long doesn't lock up the editor. Files over 500 MB are refused with a message rather than a hang.

![A 50 MB log scrolled to line 248,312](docs/images/large-file.png)

**Any encoding, kept as it was.** Texy detects the encoding when it opens a file (UTF-8, UTF-16, Windows and ISO code pages, CJK encodings and more) and shows it in the status bar. Saving writes the same encoding and line endings back. Reopen with Encoding… and Save with Encoding… switch it by hand, and Texy refuses to save characters the target encoding can't hold instead of writing `?`.

![A Windows-1251 file, detected and shown as Windows-1251 in the status bar](docs/images/encoding.png)

**Multiple cursors.** ⌥-click to add a cursor, ⌥-drag for a column, ⌥⌘↑/↓ (or ⌃⇧↑/↓) to add one above or below, ⌘D to add the next match, ⌃⌘G to select every match, and ⌘⇧L to split a selection into lines. Typing, deleting, copy and paste work at every cursor, and undo takes back a whole typing run at once. Esc goes back to one cursor. An ⌥-drag or ⌥-click past the end of a line goes into virtual space: the line is padded with spaces only when you type, so trailing comments line up. Single-cursor typing and startup cost the same as before.

![Select All Matches (⌃⌘G) renames every "config" at once, then an ⌥-drag past the line ends adds lined-up comments on three lines](docs/images/multi-cursor.gif)

**Settings window, or plain JSON.** Everything in the Settings window (⌘,) is stored in `settings.json` and `keybindings.json`, and edits to those files show up immediately. Every keyboard shortcut can be changed: click it, press the new keys, and conflicts are flagged.

<p>
  <img src="docs/images/settings-general.png" width="49%" alt="Settings, General pane">
  <img src="docs/images/settings-keys.png" width="49%" alt="Settings, Key Bindings pane">
</p>

**Also:**
- Notices when an open file changes on disk, and offers to reload it or keep your version.
- Find and replace with optional regular expressions (Sublime Text syntax, off by default), Go to Line, and duplicate, move and delete line commands.
- Word wrap, line numbers, font and size, and themes: System, Light, Dark, Paper and Midnight, or your own JSON theme.
- Drag files onto the window or the Dock icon to open them.
- Can be made the default app for text, CSV and log files in Settings → General.
- Updates itself (Sparkle) a few seconds after launch, never during it.

## The agent bar (optional)

Press ⌘K, type an instruction in plain language, such as "make this a CSV", "split these fields on `;`" or "remove the extra spaces", and press Return. Claude rewrites the selection, or the whole document if nothing is selected.

![Selecting five messy lines, asking the agent to "make this a CSV", the answer streaming into the preview and being applied, then one ⌘Z restoring the original](docs/images/agent.gif)

- The output streams into a preview over the text. The document itself isn't touched until the answer is complete.
- When it succeeds, the result is applied automatically as one undo step: one ⌘Z brings back the original exactly.
- If the call fails, is cancelled (Esc or ⌘.) or is cut off, the document stays as it was.
- ↑ and ↓ step through recent instructions, and ⌥⌘K repeats the last one.
- The model defaults to Claude Haiku 5.5 for speed. Sonnet 5.5 and Opus 5.5 can be picked in Settings → Agent.

The agent uses your own Anthropic API key. Texy asks for it the first time you press Return in the bar and keeps it in your login Keychain, never in a settings file. Nothing is sent unless you invoke the agent: text leaves your Mac only when you press Return in the bar, and what is sent is your instruction, the selection (or the document, if nothing is selected), the file name and the line count. Without a key, Texy is a plain editor and never contacts Anthropic.

## Install

Download the DMG from [Releases](https://github.com/stefanskotte/texy/releases), open it and drag Texy to Applications. The app and the DMG are signed with a Developer ID and notarized by Apple. Texy keeps itself up to date with Sparkle; updates are signed and can be turned off in Settings → Updates.

Requires macOS 14 or later.

## Build from source

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The Xcode project is generated from `project.yml`.

```sh
scripts/test.sh                       # generate the project and run the tests
scripts/release.sh --skip-notarize    # signed DMG in build/release, without notarizing
scripts/release.sh                    # signed, notarized and stapled DMG
scripts/measure-startup.sh            # Release build, median time to the first frame
scripts/publish-release.sh <version> <notes.md>   # tag, GitHub release, appcast.xml entry
swift scripts/make-icon.swift         # re-render the app icon
```

Releases are signed with the team's Developer ID; updates are signed with the EdDSA key in the login
Keychain (account `texy`), whose public half is `SUPublicEDKey` in `project.yml`. To test an update
before it is published, point Texy at another feed:
`defaults write dk.enhance-it.texy TexyUpdateFeedURL <url>`.

## Where settings live

Texy → Settings… (⌘,), or edit the files directly (Texy → Open settings.json / keybindings.json).
Texy reloads them when they change. Everything lives in `~/Library/Application Support/Texy/`:

| File | What |
|---|---|
| `settings.json` | font, theme, wrapping, reopen session, agent model, … |
| `keybindings.json` | your shortcut overrides |
| `themes/` | your own themes (`.json`) |
| `session.json`, `buffers/` | the open tabs and their unsaved text (hot exit) |
| `agent-history.json` | recent agent instructions |

The Anthropic API key is kept in the login Keychain (service `dk.enhance-it.texy.anthropic`).

## License

MIT. See [LICENSE](LICENSE).
