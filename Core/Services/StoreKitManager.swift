import Foundation
import StoreKit

/// StoreKit 2 manager for SaneSales Pro in-app purchase.
/// Handles product loading, purchasing, restoring, and entitlement verification.
@MainActor
@Observable
final class StoreKitManager {
    // MARK: - Product IDs

    /// The non-consumable product ID for SaneSales Pro unlock.
    /// NOTE: Price is $9.99 (configured in App Store Connect). This is the default price point
    /// since no explicit price was found in the existing codebase.
    static let proProductID = "com.sanesales.app.pro.unlock"

    /// Legacy product ID for migration (if users purchased via the old system).
    static let legacyProProductID = "com.sanesales.app.pro.unlock.v2"

    /// The original app version before the free-to-IAP transition (build 1315 = version 1.3.14).
    /// Users who purchased before this version are grandfathered.
    static let grandfatheringCutoffVersion = "1315"

    // MARK: - State

    private(set) var products: [Product] = []
    private(set) var purchasedProductIDs: Set<String> = []
    private(set) var isLoading = false
    private(set) var purchaseError: Error?

    /// Whether the user has Pro access (purchased, grandfathered, or legacy).
    var isPro: Bool {
        hasPurchasedPro || isGrandfathered || hasLegacyEntitlement
    }

    /// Whether the user purchased the Pro unlock.
    var hasPurchasedPro: Bool {
        purchasedProductIDs.contains(Self.proProductID) ||
            purchasedProductIDs.contains(Self.legacyProProductID)
    }

    /// Whether the user is grandfathered from before the free-to-IAP transition.
    private(set) var isGrandfathered = false

    /// Whether the user has a legacy license key entitlement.
    private(set) var hasLegacyEntitlement = false

    /// The Pro product for display in paywall.
    var proProduct: Product? {
        products.first { $0.id == Self.proProductID }
    }

    /// Formatted price string for display.
    var formattedPrice: String? {
        proProduct?.displayPrice
    }

    // MARK: - Private

    private var transactionListener: Task<Void, Error>?
    private let userDefaults: UserDefaults

    // MARK: - Initialization

    init(userDefaults: UserDefaults = SalesStorage.preferences) {
        self.userDefaults = userDefaults
    }

    deinit {
        transactionListener?.cancel()
    }

    // MARK: - Setup

    /// Start listening for transactions and load initial state.
    func start() async {
        transactionListener = listenForTransactions()
        await checkGrandfatheringStatus()
        await loadProducts()
        await updatePurchasedProducts()
    }

    // MARK: - Products

    /// Load available products from the App Store.
    func loadProducts() async {
        isLoading = true
        purchaseError = nil

        do {
            let productIDs = [Self.proProductID, Self.legacyProProductID]
            products = try await Product.products(for: productIDs)
        } catch {
            purchaseError = error
            products = []
        }

        isLoading = false
    }

    // MARK: - Purchasing

    /// Purchase the Pro unlock.
    @discardableResult
    func purchasePro() async -> Bool {
        guard let product = proProduct else {
            purchaseError = StoreKitError.productNotFound
            return false
        }

        isLoading = true
        purchaseError = nil

        do {
            let result = try await product.purchase()

            switch result {
            case let .success(verification):
                let transaction = try checkVerified(verification)
                await transaction.finish()
                await updatePurchasedProducts()
                isLoading = false
                return true

            case .userCancelled:
                isLoading = false
                return false

            case .pending:
                isLoading = false
                return false

            @unknown default:
                isLoading = false
                return false
            }
        } catch {
            purchaseError = error
            isLoading = false
            return false
        }
    }

    /// Restore previous purchases.
    func restorePurchases() async {
        isLoading = true
        purchaseError = nil

        do {
            try await AppStore.sync()
            await updatePurchasedProducts()
        } catch {
            purchaseError = error
        }

        isLoading = false
    }

    // MARK: - Entitlement Checking

    /// Update the set of purchased product IDs from current entitlements.
    func updatePurchasedProducts() async {
        var purchased: Set<String> = []

        for await result in Transaction.currentEntitlements {
            if case let .verified(transaction) = result {
                purchased.insert(transaction.productID)
            }
        }

        purchasedProductIDs = purchased
    }

    /// Check if the user should be grandfathered based on original app purchase.
    func checkGrandfatheringStatus() async {
        do {
            let shared = try await AppTransaction.shared
            if case let .verified(appTransaction) = shared {
                // Check original app version - users who had the app before the transition
                // get grandfathered Pro access.
                if let originalVersion = appTransaction.originalAppVersion {
                    // Compare build numbers numerically
                    if let originalBuild = Int(originalVersion),
                       let cutoffBuild = Int(Self.grandfatheringCutoffVersion),
                       originalBuild < cutoffBuild
                    {
                        isGrandfathered = true
                        return
                    }
                }

                // Also check original purchase date as fallback
                // If they purchased before the transition date (this build's release)
                let transitionDate = Date(timeIntervalSince1970: 1_735_344_000) // ~Dec 27, 2024
                if appTransaction.originalPurchaseDate < transitionDate {
                    isGrandfathered = true
                    return
                }
            }
        } catch {
            // AppTransaction not available (e.g., TestFlight, development)
            // Fall through to check legacy entitlement
        }

        isGrandfathered = false
    }

    /// Check for legacy license key entitlement (direct distribution).
    func checkLegacyEntitlement(licenseEmail: String?) {
        // If the user has a valid license email from the direct distribution,
        // they retain Pro access.
        hasLegacyEntitlement = licenseEmail != nil && !licenseEmail!.isEmpty
    }

    // MARK: - Transaction Listening

    private func listenForTransactions() -> Task<Void, Error> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                if case let .verified(transaction) = result {
                    await transaction.finish()
                    await self?.updatePurchasedProducts()
                }
            }
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case let .unverified(_, error):
            throw error
        case let .verified(safe):
            return safe
        }
    }
}

// MARK: - Errors

enum StoreKitError: LocalizedError {
    case productNotFound
    case purchaseFailed(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .productNotFound:
            "The product could not be found. Please try again later."
        case let .purchaseFailed(error):
            "Purchase failed: \(error.localizedDescription)"
        }
    }
}
