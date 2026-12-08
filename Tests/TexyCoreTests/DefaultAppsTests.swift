import Testing
import UniformTypeIdentifiers
@testable import TexyCore

struct DefaultAppsTests {
    private let texyID = "dk.enhance-it.texy"
    private let textEdit = DefaultApps.Handler(bundleID: "com.apple.TextEdit", name: "TextEdit")

    @Test func offersPlainTextCSVAndLogsInOrder() {
        #expect(DefaultApps.offered.map(\.identifier) == [
            UTType.plainText.identifier, UTType.commaSeparatedText.identifier, UTType.log.identifier,
        ])
        #expect(DefaultApps.offered.map(\.title) == ["Plain text (.txt)", "CSV (.csv)", "Logs (.log)"])
    }

    @Test func rowShowsTheCurrentDefaultAndOffersTheButton() {
        let row = DefaultApps.row(for: DefaultApps.offered[0], handler: textEdit, texyBundleID: texyID)
        #expect(row.label == "Plain text (.txt): TextEdit")
        #expect(row.isTexy == false)
        #expect(row.canMakeDefault)
    }

    @Test func texyCountsAsDefaultByBundleIDWhateverItsName() {
        let copy = DefaultApps.Handler(bundleID: "DK.Enhance-IT.Texy", name: "Texy (debug)")
        let row = DefaultApps.row(for: DefaultApps.offered[1], handler: copy, texyBundleID: texyID)
        #expect(row.isTexy)
        #expect(row.canMakeDefault == false)
        #expect(row.label == "CSV (.csv): Texy")
    }

    @Test func anotherAppNamedTexyIsNotTexy() {
        let impostor = DefaultApps.Handler(bundleID: "com.example.texy", name: "Texy")
        let row = DefaultApps.row(for: DefaultApps.offered[2], handler: impostor, texyBundleID: texyID)
        #expect(row.isTexy == false)
        #expect(row.canMakeDefault)
    }

    @Test func noDefaultAppReadsNone() {
        let row = DefaultApps.row(for: DefaultApps.offered[2], handler: nil, texyBundleID: texyID)
        #expect(row.label == "Logs (.log): None")
        #expect(row.canMakeDefault)
    }

    @Test func missingBundleIDIsNotTexy() {
        let row = DefaultApps.row(for: DefaultApps.offered[0],
                                  handler: .init(bundleID: nil, name: "Something"), texyBundleID: texyID)
        #expect(row.isTexy == false)
        #expect(row.label == "Plain text (.txt): Something")
    }

    @Test func rowsUseTheInjectedLookupForEachType() {
        var asked: [String] = []
        let rows = DefaultApps.rows(texyBundleID: texyID) { identifier in
            asked.append(identifier)
            return identifier == UTType.log.identifier ? .init(bundleID: texyID, name: "Texy") : textEdit
        }
        #expect(asked == DefaultApps.offered.map(\.identifier))
        #expect(rows.map(\.isTexy) == [false, false, true])
        #expect(DefaultApps.allTexy(rows) == false)
    }

    @Test func allTexyWhenEveryRowIsTexy() {
        let rows = DefaultApps.rows(texyBundleID: texyID) { _ in .init(bundleID: texyID, name: "Texy") }
        #expect(DefaultApps.allTexy(rows))
    }

    @Test func failureMessageNamesTheTypes() {
        #expect(DefaultApps.failureMessage(for: []) == nil)
        #expect(DefaultApps.failureMessage(for: [DefaultApps.offered[1]])
            == "Texy was not made the default for CSV (.csv).")
        #expect(DefaultApps.failureMessage(for: Array(DefaultApps.offered))
            == "Texy was not made the default for Plain text (.txt), CSV (.csv), Logs (.log).")
    }
}
