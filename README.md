# Texy

A small, fast plain-text editor for macOS, written in Swift and AppKit. Startup speed comes first:
the window and an empty, focused page appear before anything else is read, and your previous tabs fill
in right after.

- Tabs with hot exit: quit at any time, and every tab (saved or not) is back at the next launch
- Any encoding and line ending, kept as they were when saving
- Notices when a file changes on disk
- A built-in agent (⌘K) that rewrites the selection with Claude: the result streams into a preview and is applied on success as one undo step, so ⌘Z reverts it
- Themes, and every keyboard shortcut editable
- Updates itself (Sparkle) a few seconds after launch, never during it

Requires macOS 14 or later.

## Settings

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

## Build

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The Xcode project is generated from `project.yml`.

```sh
scripts/test.sh                       # generate the project and run the tests
scripts/measure-startup.sh            # Release build, median time to the first frame
scripts/release.sh --skip-notarize    # signed DMG in build/release, without notarizing
scripts/release.sh                    # signed, notarized and stapled DMG
scripts/publish-release.sh <version> <notes.md>   # tag, GitHub release, appcast.xml entry
swift scripts/make-icon.swift         # re-render the app icon
```

Releases are signed with the team's Developer ID; updates are signed with the EdDSA key in the login
Keychain (account `texy`), whose public half is `SUPublicEDKey` in `project.yml`. To test an update
before it is published, point Texy at another feed:
`defaults write dk.enhance-it.texy TexyUpdateFeedURL <url>`.

## License

MIT. See [LICENSE](LICENSE).
