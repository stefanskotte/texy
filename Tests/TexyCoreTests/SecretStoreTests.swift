import Testing
import Foundation
@testable import TexyCore

struct SecretStoreTests {
    @Test func inMemorySecretStoreRoundTrip() throws {
        let s = InMemorySecretStore()
        #expect(try s.read() == nil)
        try s.write("sk-1")
        #expect(try s.read() == "sk-1")
        try s.write("sk-2")
        #expect(try s.read() == "sk-2")
        try s.delete()
        #expect(try s.read() == nil)
        try s.delete()   // deleting a missing item is not an error
    }

    @Test func productionDefaultsAreBinding() {
        let k = KeychainSecretStore()
        #expect(k.service == "dk.enhance-it.texy.anthropic")
        #expect(k.account == "api-key")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEXY_KEYCHAIN_TESTS"] == "1"))
    func keychainRoundTrip() throws {
        let store = KeychainSecretStore(service: "dk.enhance-it.texy.test.\(UUID().uuidString)", account: "api-key")
        defer { try? store.delete() }
        #expect(try store.read() == nil)
        try store.write("sk-test-1")
        #expect(try store.read() == "sk-test-1")
        try store.write("sk-test-2")
        #expect(try store.read() == "sk-test-2")
        try store.delete()
        #expect(try store.read() == nil)
    }
}
