import AppKit
import TexyCore

/// Builds the menu bar from `CommandCatalog` and `MenuLayout`, with shortcuts from the resolved
/// `Keymap`. Standard AppKit actions go through the responder chain with their own selector (so
/// AppKit validates them); all other commands target the `CommandRouter`.
@MainActor
enum MenuBuilder {
    /// Submenus of File that `DocumentController` (Task 12) fills.
    static let encodingMenuIdentifier = NSUserInterfaceItemIdentifier("texy.menu.encoding")
    static let lineEndingMenuIdentifier = NSUserInterfaceItemIdentifier("texy.menu.lineEnding")
    /// Hidden items that carry a command's second and later shortcuts (e.g. ⌘T for New Tab).
    private static let extraKeyIdentifier = NSUserInterfaceItemIdentifier("texy.extraKey")

    static func build(catalog: [CommandSpec], keymap: Keymap, target: CommandRouter) -> NSMenu {
        let specs = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let main = NSMenu()

        func menu(_ title: String, _ group: MenuGroup) -> NSMenu {
            let menu = NSMenu(title: title)
            for (i, section) in MenuLayout.sections(for: group).enumerated() {
                if i > 0 { menu.addItem(.separator()) }
                for id in section {
                    guard let spec = specs[id] else { continue }
                    menu.addItem(item(for: spec, target: target))
                }
            }
            return menu
        }
        func add(_ submenu: NSMenu) {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }

        // Texy
        let app = menu("Texy", .app)
        if let hide = app.items.firstIndex(where: { ($0.representedObject as? CommandID) == .appHide }) {
            app.insertItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)),
                           keyEquivalent: "", at: hide + 1)
            app.insertItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)),
                           keyEquivalent: "", at: hide + 2)
            let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
            let servicesMenu = NSMenu(title: "Services")
            services.submenu = servicesMenu
            NSApp.servicesMenu = servicesMenu
            app.insertItem(.separator(), at: hide)
            app.insertItem(services, at: hide)
        }
        add(app)

        // File, with the Encoding and Line Endings submenus after the encoding commands.
        let file = menu("File", .file)
        if let anchor = file.items.firstIndex(where: { ($0.representedObject as? CommandID) == .fileSaveWithEncoding }) {
            for (offset, (title, id)) in [("Encoding", encodingMenuIdentifier), ("Line Endings", lineEndingMenuIdentifier)].enumerated() {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: title)
                submenu.identifier = id
                item.submenu = submenu
                item.identifier = id
                file.insertItem(item, at: anchor + 1 + offset)
            }
        }
        add(file)

        // Edit, with Find as a submenu, as in other Mac apps.
        let edit = menu("Edit", .edit)
        edit.addItem(.separator())
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = menu("Find", .find)
        edit.addItem(findItem)
        add(edit)

        add(menu("View", .view))
        add(menu("Tabs", .tabs))
        add(menu("Agent", .agent))

        let window = menu("Window", .window)
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        add(window)
        NSApp.windowsMenu = window

        let help = NSMenu(title: "Help")
        add(help)
        NSApp.helpMenu = help

        applyShortcuts(keymap, to: main)
        return main
    }

    private static func item(for spec: CommandSpec, target: CommandRouter) -> NSMenuItem {
        let item: NSMenuItem
        if let standard = MenuLayout.standardAction(for: spec.id) {
            item = NSMenuItem(title: spec.title, action: NSSelectorFromString(standard.selector), keyEquivalent: "")
            item.tag = standard.tag
        } else {
            item = NSMenuItem(title: spec.title, action: CommandRouter.action, keyEquivalent: "")
            item.target = target
        }
        item.representedObject = spec.id
        return item
    }

    /// Sets every command item's shortcut from `keymap`: the first combination on the item itself,
    /// further ones on hidden items right after it. Used at build time and on live reload.
    static func applyShortcuts(_ keymap: Keymap, to menu: NSMenu) {
        for item in menu.items.reversed() where item.identifier == extraKeyIdentifier {
            menu.removeItem(item)
        }
        for item in menu.items {
            if let submenu = item.submenu { applyShortcuts(keymap, to: submenu) }
            guard let id = item.representedObject as? CommandID else { continue }
            let combos = keymap.shortcuts[id] ?? []
            set(combos.first, on: item)
            var index = menu.index(of: item)
            for combo in combos.dropFirst() {
                let extra = NSMenuItem(title: item.title, action: item.action, keyEquivalent: "")
                extra.target = item.target
                extra.tag = item.tag
                extra.representedObject = id
                extra.identifier = extraKeyIdentifier
                extra.isHidden = true
                extra.allowsKeyEquivalentWhenHidden = true
                set(combo, on: extra)
                index += 1
                menu.insertItem(extra, at: index)
            }
        }
    }

    private static func set(_ combo: KeyCombo?, on item: NSMenuItem) {
        guard let combo else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        let equivalent = combo.menuKeyEquivalent
        item.keyEquivalent = equivalent.key
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: equivalent.modifierMask)
    }
}
