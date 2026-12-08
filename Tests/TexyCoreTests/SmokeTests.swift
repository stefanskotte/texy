import Testing
@testable import TexyCore

@Test func coreVersionIsSet() { #expect(TexyCore.version == "0.1.0") }
