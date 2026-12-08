import AppKit
import TexyCore

/// The Shortcut cell of the Key Bindings table. Click it to record: the next key-down with modifiers
/// is captured by a local event monitor (before menu key equivalents, so ⌘K doesn't open the agent).
/// Esc cancels; Delete or Backspace without modifiers clears the shortcut. Clicking elsewhere cancels.
/// Only one recorder records at a time.
@MainActor
final class ShortcutRecorderField: NSButton {
    /// A combination was recorded, or nil: clear the shortcut.
    var onRecord: ((KeyCombo?) -> Void)?
    /// A key that can't be a shortcut (no ⌘ or ⌃): shown to the user, recording goes on.
    var onRejected: ((KeyCombo) -> Void)?

    private var combos: [KeyCombo] = []
    private var monitor: Any?
    private(set) var isRecording = false
    private static weak var active: ShortcutRecorderField?

    init() {
        super.init(frame: .zero)
        bezelStyle = .push
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(clicked(_:))
        setAccessibilityLabel("Shortcut")
        updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ combos: [KeyCombo]) {
        self.combos = combos
        if !isRecording { updateTitle() }
    }

    @objc private func clicked(_ sender: Any?) {
        isRecording ? stop() : start()
    }

    func start() {
        Self.active?.stop()
        Self.active = self
        isRecording = true
        updateTitle()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.swallows(event) ?? false }
            return swallow ? nil : event
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if Self.active === self { Self.active = nil }
        updateTitle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() }   // the row was reused or the window closed
    }

    /// True when the event was taken by the recorder (not passed on).
    private func swallows(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            // A click on this field toggles it (its action); anywhere else cancels.
            if event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) {
                return false
            }
            stop()
            return false
        case .keyDown:
            break
        default:
            return false
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: KeyCombo.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.cmd) }
        if flags.contains(.control) { modifiers.insert(.ctrl) }
        if flags.contains(.option) { modifiers.insert(.alt) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if modifiers.isEmpty {
            switch event.keyCode {
            case 53:   // Esc
                stop()
                return true
            case 51, 117:   // Backspace, Delete
                stop()
                onRecord?(nil)
                return true
            default:
                break
            }
        }
        guard let combo = KeyCombo.fromKeyEvent(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                                modifiers: modifiers) else {
            NSSound.beep()
            return true
        }
        guard ShortcutEdit.isAcceptable(combo) else {
            onRejected?(combo)
            return true
        }
        stop()
        onRecord?(combo)
        return true
    }

    private func updateTitle() {
        if isRecording {
            title = "Type shortcut…"
            contentTintColor = .controlAccentColor
        } else {
            title = combos.isEmpty ? "—" : combos.map(\.displayString).joined(separator: "  ")
            contentTintColor = nil
        }
    }
}
