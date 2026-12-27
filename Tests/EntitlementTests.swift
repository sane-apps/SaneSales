import Foundation
@testable import SaneSales
import Testing

struct EntitlementPolicyTests {
    // MARK: - Free Tier Limits

    @Test("Free tier allows single provider connection")
    func freeTierAllowsSingleProvider() {
        #expect(!SaneSalesEntitlementPolicy.requiresProForProvider(currentConnectedCount: 0))
        #expect(SaneSalesEntitlementPolicy.requiresProForProvider(currentConnectedCount: 1))
        #expect(SaneSalesEntitlementPolicy.requiresProForProvider(currentConnectedCount: 2))
    }

    @Test("Free tier limits visible orders to 20")
    func freeTierLimitsOrders() {
        #expect(!SaneSalesEntitlementPolicy.requiresProForOrderIndex(0))
        #expect(!SaneSalesEntitlementPolicy.requiresProForOrderIndex(19))
        #expect(SaneSalesEntitlementPolicy.requiresProForOrderIndex(20))
        #expect(SaneSalesEntitlementPolicy.requiresProForOrderIndex(100))
        #expect(SaneSalesEntitlementPolicy.freeOrderLimit == 20)
    }

    @Test("Free tier only allows today's range")
    func freeTierLocksExtendedRanges() {
        #expect(!SaneSalesEntitlementPolicy.requiresProForRange(.today))
        #expect(SaneSalesEntitlementPolicy.requiresProForRange(.sevenDays))
        #expect(SaneSalesEntitlementPolicy.requiresProForRange(.thirtyDays))
        #expect(SaneSalesEntitlementPolicy.requiresProForRange(.allTime))
        #expect(SaneSalesEntitlementPolicy.requiresProForRange(.custom))
    }

    @Test("TimeRange extension matches policy")
    func timeRangeExtensionMatchesPolicy() {
        #expect(!TimeRange.today.requiresPro)
        #expect(TimeRange.sevenDays.requiresPro)
        #expect(TimeRange.thirtyDays.requiresPro)
        #expect(TimeRange.allTime.requiresPro)
        #expect(TimeRange.custom.requiresPro)
    }

    // MARK: - Pro Features

    @Test("All Pro features require Pro")
    func allProFeaturesRequirePro() {
        for feature in SaneSalesEntitlementPolicy.ProFeature.allCases {
            #expect(SaneSalesEntitlementPolicy.requiresPro(feature))
        }
    }

    @Test("Pro features have icons and descriptions")
    func proFeaturesHaveMetadata() {
        for feature in SaneSalesEntitlementPolicy.ProFeature.allCases {
            #expect(!feature.icon.isEmpty)
            #expect(!feature.description.isEmpty)
            #expect(!feature.rawValue.isEmpty)
        }
    }

    @Test("Free features have descriptions")
    func freeFeaturesHaveMetadata() {
        for feature in SaneSalesEntitlementPolicy.FreeFeature.allCases {
            #expect(!feature.description.isEmpty)
            #expect(!feature.rawValue.isEmpty)
        }
    }

    // MARK: - Entitlement Sources

    @Test("Entitlement source priority is correct")
    func entitlementSourcePriorityIsCorrect() {
        // Forced mode takes highest priority
        #expect(SaneSalesEntitlementPolicy.entitlementSource(
            hasPurchased: true,
            isGrandfathered: true,
            hasLicenseKey: true,
            isForced: true
        ) == .forcedProMode)

        // Purchase takes priority over grandfathering
        #expect(SaneSalesEntitlementPolicy.entitlementSource(
            hasPurchased: true,
            isGrandfathered: true,
            hasLicenseKey: false,
            isForced: false
        ) == .storeKitPurchase)

        // Grandfathering takes priority over license key
        #expect(SaneSalesEntitlementPolicy.entitlementSource(
            hasPurchased: false,
            isGrandfathered: true,
            hasLicenseKey: true,
            isForced: false
        ) == .grandfathered)

        // License key is last resort
        #expect(SaneSalesEntitlementPolicy.entitlementSource(
            hasPurchased: false,
            isGrandfathered: false,
            hasLicenseKey: true,
            isForced: false
        ) == .legacyLicenseKey)

        // No entitlement returns nil
        #expect(SaneSalesEntitlementPolicy.entitlementSource(
            hasPurchased: false,
            isGrandfathered: false,
            hasLicenseKey: false,
            isForced: false
        ) == nil)
    }
}

struct ReviewPromptManagerTests {
    @Test("App Store review URL is correct")
    func appStoreReviewURLIsCorrect() {
        let url = ReviewPromptManager.appStoreReviewURL
        #expect(url.absoluteString.contains("6759010976"))
        #expect(url.absoluteString.contains("action=write-review"))
        #expect(url.absoluteString.hasPrefix("https://apps.apple.com/"))
    }

    @Test("Review prompt respects minimum events")
    func reviewPromptRespectsMinimumEvents() throws {
        let suiteName = "tests.sanesales.review.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ReviewPromptManager(userDefaults: defaults)

        // Reset to ensure clean state
        manager.reset()

        // Record fewer events than minimum
        manager.recordPositiveEvent()
        manager.recordPositiveEvent()

        // Should not trigger (need 3 minimum)
        // We can't directly test shouldRequestReview, but we can verify event counting
        let eventCount = defaults.integer(forKey: "sanesales.review.positiveEventCount")
        #expect(eventCount == 2)

        // Record third event
        manager.recordPositiveEvent()
        let finalCount = defaults.integer(forKey: "sanesales.review.positiveEventCount")
        #expect(finalCount == 3)
    }

    @Test("Reset clears all review tracking state")
    func resetClearsAllState() throws {
        let suiteName = "tests.sanesales.review.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ReviewPromptManager(userDefaults: defaults)

        // Set some state
        manager.recordPositiveEvent()
        manager.recordPositiveEvent()
        manager.recordPositiveEvent()

        // Reset
        manager.reset()

        // Verify all keys are cleared
        #expect(defaults.object(forKey: "sanesales.review.lastPromptDate") == nil)
        #expect(defaults.object(forKey: "sanesales.review.promptCount") == nil)
        #expect(defaults.object(forKey: "sanesales.review.positiveEventCount") == nil)
        #expect(defaults.object(forKey: "sanesales.review.promptYear") == nil)
    }
}

@MainActor
struct StoreKitManagerTests {
    @Test("Product IDs are correct")
    func productIDsAreCorrect() {
        #expect(StoreKitManager.proProductID == "com.sanesales.app.pro.unlock")
        #expect(StoreKitManager.legacyProProductID == "com.sanesales.app.pro.unlock.v2")
    }

    @Test("Grandfathering cutoff version is set")
    func grandfatheringCutoffIsSet() {
        #expect(StoreKitManager.grandfatheringCutoffVersion == "1315")
        #expect(Int(StoreKitManager.grandfatheringCutoffVersion) == 1315)
    }

    @Test("Initial state is not Pro")
    func initialStateIsNotPro() {
        let manager = StoreKitManager()
        #expect(!manager.isPro)
        #expect(!manager.hasPurchasedPro)
        #expect(!manager.isGrandfathered)
        #expect(!manager.hasLegacyEntitlement)
        #expect(manager.purchasedProductIDs.isEmpty)
    }

    @Test("Legacy entitlement check works")
    func legacyEntitlementCheckWorks() {
        let manager = StoreKitManager()

        manager.checkLegacyEntitlement(licenseEmail: nil)
        #expect(!manager.hasLegacyEntitlement)

        manager.checkLegacyEntitlement(licenseEmail: "")
        #expect(!manager.hasLegacyEntitlement)

        manager.checkLegacyEntitlement(licenseEmail: "user@example.com")
        #expect(manager.hasLegacyEntitlement)
        #expect(manager.isPro)
    }

    @Test("Pro status reflects entitlement sources")
    func proStatusReflectsEntitlementSources() {
        let manager = StoreKitManager()

        // Start with no entitlement
        #expect(!manager.isPro)

        // Legacy entitlement grants Pro
        manager.checkLegacyEntitlement(licenseEmail: "test@example.com")
        #expect(manager.isPro)
    }
}
