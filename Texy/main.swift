import AppKit
import os

StartupMetrics.beginLaunch()
EditorFactory.prewarm()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
