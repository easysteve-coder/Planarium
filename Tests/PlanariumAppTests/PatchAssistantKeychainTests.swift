import Foundation
import XCTest
import PlanariumPatchAssistant
@testable import Planarium

/// Point 7 A3: the real keychain adapter, under its own throwaway service name, always cleaned up.
/// (The ad-hoc signed bundle's access after re-signing is a separate bundle probe.)
final class PatchAssistantKeychainTests: XCTestCase {
    func testStoreReadUpdateDeleteUnderOwnService() throws {
        let store = KeychainSecretStore(service: "de.planarium.patch-assistant.tests.\(UUID().uuidString)")
        let account = "openAICompatible|https://a.example.org:443/v1/chat/completions"
        defer { try? store.delete(account: account) }
        XCTAssertFalse(try store.exists(account: account))
        XCTAssertNil(try store.read(account: account))
        try store.write("first-SECRET", account: account)
        XCTAssertTrue(try store.exists(account: account))
        XCTAssertEqual(try store.read(account: account), "first-SECRET")
        try store.write("second-SECRET", account: account)
        XCTAssertEqual(try store.read(account: account), "second-SECRET", "an update replaces, never duplicates")
        XCTAssertNil(try store.read(account: "anthropic|https://api.anthropic.com:443/v1/messages"), "another profile has no key")
        try store.delete(account: account)
        XCTAssertFalse(try store.exists(account: account))
        XCTAssertNoThrow(try store.delete(account: account), "deleting nothing is not an error")
        XCTAssertNotEqual(KeychainSecretStore.productionService, store.service)
    }
}
