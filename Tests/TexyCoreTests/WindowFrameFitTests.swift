import CoreGraphics
import Testing
@testable import TexyCore

struct WindowFrameFitTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func fullyVisibleFrameIsUnchanged() {
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(WindowFrameFit.fit(frame, screens: [screen]) == frame)
    }

    @Test func frameOnUnpluggedMonitorMovesToMain() throws {
        let result = try #require(WindowFrameFit.fit(CGRect(x: 2000, y: 100, width: 800, height: 600), screens: [screen]))
        #expect(screen.contains(result))
        #expect(result.size == CGSize(width: 800, height: 600))
        #expect(result.midX == screen.midX && result.midY == screen.midY)
    }

    @Test func tooLargeFrameShrinksToScreen() throws {
        let result = try #require(WindowFrameFit.fit(CGRect(x: 0, y: 0, width: 3000, height: 2000), screens: [screen]))
        #expect(result.width <= 1440 && result.height <= 900)
        #expect(screen.contains(result))
    }

    @Test func partlyOffScreenFrameIsShiftedInside() throws {
        let result = try #require(WindowFrameFit.fit(CGRect(x: 1000, y: 100, width: 800, height: 600), screens: [screen]))
        #expect(result.origin.x == 640)
        #expect(result.size == CGSize(width: 800, height: 600))
    }

    @Test func mostlyOffScreenFrameIsCentredOnMain() throws {
        // 100 of 800 points visible: under a third.
        let result = try #require(WindowFrameFit.fit(CGRect(x: 1340, y: 100, width: 800, height: 600), screens: [screen]))
        #expect(result.midX == screen.midX)
    }

    @Test func frameOnSecondScreenStaysThere() {
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let frame = CGRect(x: 1600, y: 100, width: 800, height: 600)
        #expect(WindowFrameFit.fit(frame, screens: [screen, second]) == frame)
    }

    @Test func tinyFrameOrNoScreensGivesNil() {
        #expect(WindowFrameFit.fit(CGRect(x: 0, y: 0, width: 100, height: 100), screens: [screen]) == nil)
        #expect(WindowFrameFit.fit(CGRect(x: 0, y: 0, width: 800, height: 600), screens: []) == nil)
    }
}
