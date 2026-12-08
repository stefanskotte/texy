import AppKit
import TexyCore

/// Target of every catalog menu item that is not a standard AppKit action. Items carry their
/// `CommandID` in `representedObject`; a command without a handler (one a later task implements) is
/// shown but disabled.
@MainActor
final class CommandRouter: NSObject, NSMenuItemValidation {
    var handlers: [CommandID: () -> Void] = [:]
    /// Optional enablement; a handler without a validator is always enabled.
    var validators: [CommandID: () -> Bool] = [:]
    /// Optional checkmark state (Word Wrap, Line Numbers).
    var states: [CommandID: () -> Bool] = [:]

    /// The items' action. The Objective-C name avoids `NSObject.perform(_:)` (`performSelector:`),
    /// which `#selector(perform(_:))` would otherwise pick.
    static let action = Selector(("performCommand:"))

    @objc(performCommand:) func perform(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? CommandID else { return }
        handlers[id]?()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.representedObject as? CommandID, handlers[id] != nil else { return false }
        if let state = states[id] { item.state = state() ? .on : .off }
        return validators[id]?() ?? true
    }
}
