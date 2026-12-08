import AppKit
import os

StartupMetrics.beginLaunch()
EditorFactory.prewarm()
// Texy has its own session and frame restore: AppKit's window restoration (and its "reopen windows?"
// alert after a crash) is switched off before the app object exists.
// This registration, with `isRestorable = false` on every window, is what actually blocks restoration.
UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false, "ApplePersistenceIgnoreState": true])
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
