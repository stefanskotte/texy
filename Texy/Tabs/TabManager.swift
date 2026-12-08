import Foundation
import TexyCore

/// The open tabs, their order and the active one. Order logic lives in `TabOrder` (TexyCore).
@MainActor
final class TabManager {
    private(set) var tabs: [Tab] = []
    private(set) var active: Tab?
    /// Called after any change to the tabs, their order or the active tab.
    var onChange: (() -> Void)?

    private var order = TabOrder<UUID>()
    private var byID: [UUID: Tab] = [:]

    func add(_ tab: Tab, activate: Bool) {
        byID[tab.id] = tab
        order.add(tab.id, activate: activate)
        sync()
    }

    /// Adds `newTabs` in order with one change notification (session restore). `activating` (one of
    /// them) becomes active; otherwise the active tab stays (or the first becomes active).
    func add(_ newTabs: [Tab], activating: Tab?) {
        for tab in newTabs {
            byID[tab.id] = tab
            order.add(tab.id, activate: false)
        }
        if let activating { order.activate(activating.id) }
        sync()
    }

    func activate(_ tab: Tab) {
        order.activate(tab.id)
        sync()
    }

    /// Removes the tab (the caller has asked about unsaved changes and tears the tab down).
    func close(_ tab: Tab) {
        order.remove(tab.id)
        byID[tab.id] = nil
        sync()
    }

    func move(from: Int, to: Int) {
        order.move(from: from, to: to)
        sync()
    }

    func next() { order.next(); sync() }
    func previous() { order.previous(); sync() }

    /// 0-based; 8 (the ⌘9 slot) means the last tab.
    func goto(index: Int) { order.goto(index: index); sync() }

    func tab(for identity: FileIdentity) -> Tab? {
        tabs.first { tab in tab.fileURL.map { FileIdentity($0) == identity } ?? false }
    }

    func tab(id: UUID) -> Tab? { byID[id] }

    /// `Untitled`, `Untitled 2`, …: the lowest free number among untitled tabs.
    func nextUntitledName() -> String {
        UntitledName.next(existing: tabs.filter { $0.fileURL == nil }.map(\.untitledName))
    }

    private func sync() {
        tabs = order.ids.compactMap { byID[$0] }
        active = order.activeID.flatMap { byID[$0] }
        onChange?()
    }
}
