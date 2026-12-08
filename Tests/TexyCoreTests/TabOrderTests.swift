import Testing
@testable import TexyCore

struct TabOrderTests {
    private func order(_ ids: [Int], active: Int? = nil) -> TabOrder<Int> {
        var o = TabOrder<Int>()
        for id in ids { o.add(id, activate: false) }
        if let active { o.activate(active) }
        return o
    }

    @Test func addAppendsAndOptionallyActivates() {
        var o = TabOrder<Int>()
        o.add(1, activate: false)
        #expect(o.activeID == 1)   // the first tab is always active
        o.add(2, activate: false)
        #expect(o.ids == [1, 2])
        #expect(o.activeID == 1)
        o.add(3, activate: true)
        #expect(o.activeID == 3)
        o.add(2, activate: false)   // already present: no duplicate
        #expect(o.ids == [1, 2, 3])
    }

    @Test func nextAndPreviousWrap() {
        var o = order([1, 2, 3], active: 3)
        o.next()
        #expect(o.activeID == 1)
        o.previous()
        #expect(o.activeID == 3)
        o.previous()
        #expect(o.activeID == 2)
    }

    @Test func gotoIndexWithNinthSlotMeaningLast() {
        var o = order([1, 2, 3, 4], active: 1)
        o.goto(index: 2)
        #expect(o.activeID == 3)
        o.goto(index: 6)   // no 7th tab: unchanged
        #expect(o.activeID == 3)
        o.goto(index: 8)   // ⌘9: last tab
        #expect(o.activeID == 4)
        var many = order(Array(1...12), active: 1)
        many.goto(index: 7)
        #expect(many.activeID == 8)
        many.goto(index: 8)
        #expect(many.activeID == 12)
    }

    @Test func closingActiveActivatesRightNeighbourElseLeft() {
        var o = order([1, 2, 3], active: 2)
        o.remove(2)
        #expect(o.ids == [1, 3])
        #expect(o.activeID == 3)
        o.remove(3)
        #expect(o.activeID == 1)
        o.remove(1)
        #expect(o.ids.isEmpty)
        #expect(o.activeID == nil)
    }

    @Test func closingInactiveKeepsActive() {
        var o = order([1, 2, 3], active: 3)
        o.remove(1)
        #expect(o.activeID == 3)
        o.remove(42)   // unknown: no-op
        #expect(o.ids == [2, 3])
    }

    @Test func moveReorders() {
        var o = order([1, 2, 3, 4], active: 2)
        o.move(from: 0, to: 3)
        #expect(o.ids == [2, 3, 4, 1])
        o.move(from: 3, to: 0)
        #expect(o.ids == [1, 2, 3, 4])
        o.move(from: 1, to: 9)   // clamped
        #expect(o.ids == [1, 3, 4, 2])
        #expect(o.activeID == 2)
    }

    @Test func untitledNames() {
        #expect(UntitledName.next(existing: []) == "Untitled")
        #expect(UntitledName.next(existing: ["Untitled"]) == "Untitled 2")
        #expect(UntitledName.next(existing: ["Untitled", "Untitled 2", "notes.txt"]) == "Untitled 3")
        #expect(UntitledName.next(existing: ["Untitled 2"]) == "Untitled")
        #expect(UntitledName.next(existing: ["Untitled", "Untitled 3"]) == "Untitled 2")
    }
}
