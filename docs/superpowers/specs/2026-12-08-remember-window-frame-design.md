# Remember window size and position: design

**Status:** approved by the user on 2026-12-08.

## Intent
The user wants the window to come back at its last size and position on every launch, as an option of its own. Today the frame is restored only when "Reopen session on launch" is on.

## Goals
- Add the Settings → General checkbox **"Remember window size and position"**, on by default. It is stored in settings.json as `rememberWindowFrame` (Bool, default `true`).
- When the checkbox is on, apply the saved frame (`SessionSnapshot.windowFrame`) at launch, before the first frame, whether or not `reopenSessionOnLaunch` is on.
- If the saved frame isn't sufficiently visible on any current screen (a monitor was unplugged, or the resolution changed), move it onto the screen and shrink it to fit that screen's visible area. The window never opens off-screen or larger than the screen.
- When the checkbox is off, use the default size, centred.

## Non-goals
- Per-file or per-tab window frames.
- Multiple windows.
- AppKit `setFrameAutosaveName`.

## Approaches
1. **Reuse the frame Texy already saves in session.json** (chosen). There is only one source of truth, and nothing extra is read at launch.
2. AppKit frame autosave. Rejected: it keeps a second, competing record and has no clean off switch tied to settings.json.

## Builder's calls
- The threshold for "sufficiently visible".
- The exact place in TexyCore for the frame-fitting logic. It must be a pure function with tests.
- How `RestoreScope.restoresFrame` gets the new setting.

The startup gate applies: no regression over +10 ms.
