import Testing
import Foundation
@testable import TexyCore

struct AgentHistoryTests {
    private func url() throws -> URL { try TempDir.make().appending(path: "agent-history.json") }

    @Test func historyDedupesAndCaps() throws {
        let u = try url()
        let h = AgentHistory(url: u, limit: 3)
        h.add("one"); h.add("two"); h.add("three")
        h.add("  one  ")          // trimmed duplicate moves to front
        #expect(h.items == ["one", "three", "two"])
        h.add("four")             // cap at 3
        #expect(h.items == ["four", "one", "three"])
        h.add("   "); h.add("")
        #expect(h.items == ["four", "one", "three"])
    }

    @Test func historyPersists() throws {
        let u = try url()
        let h = AgentHistory(url: u)
        h.add("fix grammar"); h.add("translate")
        let reloaded = AgentHistory(url: u)
        #expect(reloaded.items == ["translate", "fix grammar"])
    }

    @Test func corruptFileStartsEmpty() throws {
        let u = try url()
        try Data("{nope".utf8).write(to: u)
        let h = AgentHistory(url: u)
        #expect(h.items.isEmpty)
        h.add("a")
        #expect(AgentHistory(url: u).items == ["a"])
    }

    @Test func limitAppliedOnLoad() throws {
        let u = try url()
        try JSONEncoder().encode(["a", "b", "c", "d"]).write(to: u)
        #expect(AgentHistory(url: u, limit: 2).items == ["a", "b"])
    }

    @Test func negativeLimitDoesNotCrash() throws {
        let u = try url()
        try JSONEncoder().encode(["a", "b"]).write(to: u)
        let h = AgentHistory(url: u, limit: -5)
        #expect(h.items.isEmpty)
        h.add("x")
        #expect(h.items.isEmpty)
    }
}
