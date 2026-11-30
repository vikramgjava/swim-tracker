import XCTest
@testable import SwimTracker

final class KeychainMigrationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var keychain: KeychainStore!
    private var suite: String!

    override func setUp() {
        suite = "test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        keychain = KeychainStore(service: "test.swimtracker.\(UUID().uuidString)")
    }

    override func tearDown() {
        keychain.remove(APIKeyStore.account)
        defaults.removePersistentDomain(forName: suite)
    }

    func testMigratesLegacyKeyAndRemovesIt() {
        defaults.set("sk-ant-test-123", forKey: APIKeyStore.legacyDefaultsKey)
        XCTAssertTrue(APIKeyStore.migrateFromUserDefaults(defaults, keychain: keychain))
        XCTAssertEqual(keychain.string(for: APIKeyStore.account), "sk-ant-test-123")
        XCTAssertNil(defaults.string(forKey: APIKeyStore.legacyDefaultsKey))
    }

    func testMigrationRunsOnlyOnce() {
        defaults.set("first", forKey: APIKeyStore.legacyDefaultsKey)
        APIKeyStore.migrateFromUserDefaults(defaults, keychain: keychain)
        XCTAssertFalse(APIKeyStore.migrateFromUserDefaults(defaults, keychain: keychain))
        XCTAssertEqual(keychain.string(for: APIKeyStore.account), "first")
    }

    func testExistingKeychainKeyWins() {
        keychain.set("keychain", for: APIKeyStore.account)
        defaults.set("stale", forKey: APIKeyStore.legacyDefaultsKey)
        XCTAssertFalse(APIKeyStore.migrateFromUserDefaults(defaults, keychain: keychain))
        XCTAssertEqual(keychain.string(for: APIKeyStore.account), "keychain")
        XCTAssertNil(defaults.string(forKey: APIKeyStore.legacyDefaultsKey))
    }

    func testProfileDecodesWithMissingFields() throws {
        let partial = #"{"eventName":"Test swim","goalDistance":2000}"#
        let p = try JSONDecoder().decode(AthleteProfile.self, from: Data(partial.utf8))
        XCTAssertEqual(p.eventName, "Test swim")
        XCTAssertEqual(p.goalDistance, 2000)
        XCTAssertEqual(p.poolLength, AthleteProfile.default.poolLength)
    }
}
