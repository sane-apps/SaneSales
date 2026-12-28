import Foundation
import Observation
import StoreKit

/// StoreKit 2 manager for SaneSales Pro in-app purchase.
/// Handles product loading, purchasing, restoring, and entitlement verification.
@MainActor
@Observable
final class StoreKitManager {
    // MARK: - Product IDs

    static let proProductID = "com.sanesales.app.pro.unlock"
    static let legacyProProductID = "com.sanesales.app.pro.unlock.v2"
    private static let unlocks: Set<String> = [proProductID, legacyProProductID]

    // MARK: - State

    private(set) var products: [StoreKit.Product] = []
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
    var proProduct: StoreKit.Product? {
        products.first { $0.id == Self.proProductID }
    }

    /// Formatted price string for display.
    var formattedPrice: String? {
        proProduct?.displayPrice
    }

    // MARK: - Private

    @ObservationIgnored private var transactionListener: Task<Void, Never>?
    private(set) var hasRefreshed = false
    private var generation = 0
    deinit {
        transactionListener?.cancel()
    }

    // MARK: - Setup

    /// Start listening for transactions and load initial state.
    func start() async {
        if transactionListener == nil { transactionListener = listenForTransactions() }
        await updatePurchasedProducts()
        await loadProducts()
    }

    // MARK: - Products

    /// Load available products from the App Store.
    func loadProducts() async {
        isLoading = true
        purchaseError = nil

        do {
            let productIDs = [Self.proProductID, Self.legacyProProductID]
            products = try await StoreKit.Product.products(for: productIDs)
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
                guard Self.unlocks.contains(transaction.productID) else {
                    isLoading = false
                    return false
                }
                await updatePurchasedProducts()
                await transaction.finish()
                isLoading = false
                return isPro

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
        generation += 1
        let current = generation
        var purchased = Set<String>()
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let transaction) where Self.unlocks.contains(transaction.productID):
                if transaction.revocationDate == nil { purchased.insert(transaction.productID) }
            case .unverified(let transaction, _) where purchasedProductIDs.contains(transaction.productID):
                purchased.insert(transaction.productID)
            default: break
            }
        }
        guard current == generation else { return }
        purchasedProductIDs = purchased
        guard let receipt = try? await AppTransaction.shared, current == generation,
              case let .verified(transaction) = receipt,
              let eligible = Self.wasUnrestricted(transaction.originalAppVersion, mac: Self.isMac) else { return }
        isGrandfathered = eligible
        hasRefreshed = true
    }

    #if os(macOS)
    private static let isMac = true
    #else
    private static let isMac = false
    #endif

    static func wasUnrestricted(_ version: String, mac: Bool) -> Bool? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } && Int($0) != nil }),
              let first = parts.first.flatMap({ Int($0) }), first > 0 else { return nil }
        if mac {
            guard (2...3).contains(parts.count) else { return nil }
            return version.compare("1.3.14", options: .numeric) != .orderedDescending
        }
        return parts.count == 1 ? first <= 1315 : nil
    }

    func updateLicense(isPro: Bool) {
        hasLegacyEntitlement = isPro
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task { [weak self] in
            for await result in Transaction.updates {
                guard case let .verified(transaction) = result,
                      Self.unlocks.contains(transaction.productID), let self else { continue }
                await self.updatePurchasedProducts()
                await transaction.finish()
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
