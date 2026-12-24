import Foundation
import Security
import Testing

@testable import SaneSales

struct KeychainServiceTests {
    @Test("Only explicit automation and test hosts use isolated storage")
    func isolationRouting() {
        func isolated(_ arguments: [String] = [], _ environment: [String: String] = [:]) -> Bool {
            SalesStorage.needsIsolation(arguments: arguments, environment: environment, hosted: false)
        }
        #expect(!isolated())
        #expect(!isolated(["--demo"]))
        #expect(!isolated(["--sane-no-keychain"]))
        #expect(!isolated([], ["SANEAPPS_DISABLE_KEYCHAIN": "1"]))
        #expect(isolated(["--uitest-reset"]))
        #expect(isolated(["--uitest-isolated"]))
        #expect(isolated(["--demo", "--sane-no-keychain"]))
        #expect(isolated(["--demo"], ["SANEAPPS_DISABLE_KEYCHAIN": "1"]))
        for provider in ["LEMONSQUEEZY", "GUMROAD", "STRIPE"] {
            #expect(isolated([], ["SANEAPPS_TEST_\(provider)_API_KEY_B64": "fixture"]))
        }
        #expect(isolated([], ["XCTestConfigurationFilePath": "test"]))
        #expect(isolated([], ["XCTestSessionIdentifier": "test"]))
        #expect(SalesStorage.needsIsolation(arguments: [], environment: [:], hosted: true))
    }

    @Test("Hosted tests share no provider, app, widget or license store with a live session")
    func isolatedTestStores() throws {
        try #require(SalesStorage.isIsolated)
        let app = SalesStorage.preferences
        let widgets = SharedStore.userDefaults()
        #expect(app !== UserDefaults.standard)
        #expect(widgets !== UserDefaults.standard)
        #expect(widgets !== app)
        #expect(widgets === SalesStorage.testWidgets)
        let licenseKeys = try #require(KeychainService.testLicenseKeys)
        let key = "fixture-" + UUID().uuidString
        defer { KeychainService.delete(account: key) }
        licenseKeys.set(true, forKey: key)
        #expect(KeychainService.save(string: "fixture", account: key))
        #expect(KeychainService.loadString(account: key) == "fixture")
        #expect(KeychainService.delete(account: key))
        #expect(!KeychainService.exists(account: key))
        #expect(licenseKeys.bool(forKey: key) == true)
        licenseKeys.delete(key)
        #expect(licenseKeys.bool(forKey: key) == nil)
    }

    @Test("Provider API keys sync through the user's iCloud Keychain")
    func providerKeysSyncThroughUsersICloudKeychain() {
        #expect(KeychainService.synchronizesProviderKeysWithICloud)

        let localQuery = KeychainService.localKeychainQuery(account: KeychainService.lemonSqueezyAPIKey)
        #expect(localQuery[kSecAttrSynchronizable as String] == nil)

        let syncedQuery = KeychainService.synchronizableKeychainQuery(account: KeychainService.lemonSqueezyAPIKey)
        #expect(syncedQuery[kSecAttrSynchronizable as String] as? Bool == true)
    }

    @Test("Release-style no-keychain bypass stays available outside debug builds")
    func releaseStyleBypassStillWorks() {
        #expect(KeychainService.shouldBypassKeychain(
            environment: ["SANEAPPS_DISABLE_KEYCHAIN": "1"],
            arguments: ["SaneSales"],
            isDebugBuild: false
        ))

        #expect(KeychainService.shouldBypassKeychain(
            environment: [:],
            arguments: ["SaneSales", "--sane-no-keychain"],
            isDebugBuild: false
        ))

        #expect(!KeychainService.shouldBypassKeychain(
            environment: [:],
            arguments: ["SaneSales"],
            isDebugBuild: false
        ))
    }

    @Test("Legacy no-keychain values migrate into the primary defaults domain")
    func legacyFallbackMigratesForward() {
        let primarySuite = "KeychainServiceTests.primary.\(UUID().uuidString)"
        let legacySuite = "KeychainServiceTests.legacy.\(UUID().uuidString)"
        let key = "sane.no-keychain.com.sanesales.test.license_key"

        let primaryDefaults = UserDefaults(suiteName: primarySuite)!
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        primaryDefaults.removePersistentDomain(forName: primarySuite)
        legacyDefaults.removePersistentDomain(forName: legacySuite)
        defer {
            primaryDefaults.removePersistentDomain(forName: primarySuite)
            legacyDefaults.removePersistentDomain(forName: legacySuite)
        }

        legacyDefaults.set("test-pro", forKey: key)

        let migratedValue = KeychainService.fallbackString(
            forKey: key,
            primaryDefaults: primaryDefaults,
            legacyDefaults: legacyDefaults
        )

        #expect(migratedValue == "test-pro")
        #expect(primaryDefaults.string(forKey: key) == "test-pro")
        #expect(legacyDefaults.object(forKey: key) == nil)
    }
}
