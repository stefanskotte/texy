import CoreGraphics
import Testing
@testable import TexyCore

struct GutterInsetTests {
    // Restoring a wide (no-wrap) text: the gutter appears with the editor while the clip is at 0, so
    // the text's first columns were under it.
    @Test func gutterShownOverWideTextKeepsLeftEdgeVisible() {
        let x = GutterInset.originX(0, oldInset: 0, newInset: 59, documentWidth: 1091, clipWidth: 900)
        #expect(x == -59)
    }

    // Opening a large file in a shown editor: the gutter widens from 2 to 6 digits after the text arrives.
    @Test func gutterWideningAtLeftEdgeStaysAtLeftEdge() {
        let x = GutterInset.originX(-31, oldInset: 31, newInset: 59, documentWidth: 1091, clipWidth: 900)
        #expect(x == -59)
    }

    @Test func gutterHiddenOverWideTextLeavesNoGap() {
        let x = GutterInset.originX(-59, oldInset: 59, newInset: 0, documentWidth: 1091, clipWidth: 900)
        #expect(x == 0)
    }

    @Test func scrolledSidewaysKeepsTheSameColumnAtTheLeftEdge() {
        // Column 300 is at the visible left edge before and after.
        let x = GutterInset.originX(241, oldInset: 59, newInset: 66, documentWidth: 5000, clipWidth: 900)
        #expect(x + 66 == 300)
    }

    @Test func clampedToTheScrollableRange() {
        // Scrolled to the far right; a narrower gutter can't scroll past the text's right edge.
        let right = GutterInset.originX(191, oldInset: 59, newInset: 31, documentWidth: 1091, clipWidth: 900)
        #expect(right == 191)
        // A text narrower than the clip sits beside the gutter.
        let narrow = GutterInset.originX(0, oldInset: 0, newInset: 31, documentWidth: 852, clipWidth: 883)
        #expect(narrow == -31)
    }

    @Test func rightInsetWidensTheRange() {
        let x = GutterInset.originX(500, oldInset: 0, newInset: 0, documentWidth: 1000, clipWidth: 900, rightInset: 15)
        #expect(x == 115)
    }
}
