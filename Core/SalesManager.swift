import Foundation
import SwiftUI
#if canImport(WidgetKit)
    import WidgetKit
#endif

/// Central state manager for all sales data. Coordinates providers, caching, and UI state.
@MainActor
@Observable
final class SalesManager {
    // MARK: - State

    var orders: [Order] = []
    var products: [Product] = []
    var stores: [Store] = []
    var metrics: SalesMetrics = .empty

    var isLoading = false
    var error: SalesAPIError?
    var lastUpdated: Date?

    // Per-provider connection state (stored, not computed — SwiftUI can't observe Keychain reads)
    var isLemonSqueezyConnected = false
    var isGumroadConnected = false
    var isStripeConnected = false

    var trialState: SaneSalesTrialState = .notStarted
    var isDemoModeActive = false

    private var paidProAccess = false
    private var forcedProAccess = false
    private var demoModeAccess = false
    private var hasLoadedCachedData = false

    /// Effective Pro-style UI access. Demo mode can show complete sample data, but it is not live provider access.
    var isPro: Bool = false {
        didSet {
            reloadWidgets()
        }
    }

    var hasLiveProviderAccess: Bool {
        paidProAccess || forcedProAccess
    }

    func updateProAccess(
        isPaidPro: Bool,
        forcePro: Bool = false,
        demoModeEnabled: Bool = false,
        now: Date = Date()
    ) {
        let shouldClearLoadedLiveData = isPro && !isPaidPro && !forcePro && !demoModeEnabled
        paidProAccess = isPaidPro
        forcedProAccess = forcePro
        demoModeAccess = demoModeEnabled
        isDemoModeActive = demoModeEnabled
        reevaluateProAccess(now: now)
        if shouldClearLoadedLiveData {
            clearLoadedSalesData()
        }
    }

    private func reevaluateProAccess(now _: Date = Date()) {
        let paidOrForced = paidProAccess || forcedProAccess
        trialState = .notStarted
        if !paidOrForced {
            SaneSalesTrialPolicy.reset()
        }
        SharedStore.setPaidProEnabled(paidOrForced)
        isPro = hasLiveProviderAccess || demoModeAccess
        if hasLiveProviderAccess {
            loadCachedDataIfNeeded()
        }
    }

    var isAnyConnected: Bool {
        !connectedProviders.isEmpty
    }

    /// Most common currency across all orders (falls back to store currency, then USD).
    var primaryCurrency: String {
        guard !orders.isEmpty else {
            return stores.first?.currency ?? "USD"
        }
        let counts = Dictionary(grouping: orders, by: \.currency).mapValues(\.count)
        return counts.max(by: { $0.value < $1.value })?.key ?? "USD"
    }

    var connectedProviders: [SalesProviderType] {
        var result: [SalesProviderType] = []
        if isLemonSqueezyConnected || (!isDemoModeActive && historyCount > 0) { result.append(.lemonSqueezy) }
        if isGumroadConnected { result.append(.gumroad) }
        if isStripeConnected { result.append(.stripe) }
        if !isDemoModeActive {
            result += SalesProviderType.billing.filter { billingProviders[$0] != nil }
        }
        return result
    }

    var hasStoredProviderCredentials: Bool {
        KeychainService.exists(account: KeychainService.lemonSqueezyAPIKey) ||
            KeychainService.exists(account: KeychainService.gumroadAPIKey) ||
            KeychainService.exists(account: KeychainService.stripeAPIKey) ||
            SalesProviderType.billing.contains { KeychainService.exists(account: $0.billingAccount) }
    }

    /// True when a free-tier user tries to add a second provider.
    /// Used by the UI to show the Pro upsell instead of connecting.
    var needsProForAdditionalProvider: Bool {
        !hasLiveProviderAccess
    }

    func requiresProForProviderConnection(_: SalesProviderType) -> Bool {
        !hasLiveProviderAccess
    }

    var planScopedOrders: [Order] {
        guard isPro else { return [] }
        return orders
    }

    var planScopedMetrics: SalesMetrics {
        SalesMetrics.compute(from: planScopedOrders)
    }

    func allOrders(filteredBy provider: SalesProviderType?, in interval: DateInterval? = nil) -> [Order] {
        let providerScoped: [Order]
        if let provider {
            providerScoped = orders.filter { $0.provider == provider }
        } else {
            providerScoped = orders
        }
        return filtered(source: providerScoped, containedIn: interval)
    }

    func latestPaidOrder(filteredBy provider: SalesProviderType? = nil) -> Order? {
        guard isPro else { return nil }
        let providerScoped: [Order]
        if let provider {
            providerScoped = orders.filter { $0.provider == provider }
        } else {
            providerScoped = orders
        }
        return providerScoped
            .filter { $0.status == .paid }
            .max { $0.createdAt < $1.createdAt }
    }

    func planScopedOrders(filteredBy provider: SalesProviderType?, in interval: DateInterval? = nil) -> [Order] {
        let source = planScopedOrders
        let providerScoped: [Order]
        if let provider {
            providerScoped = source.filter { $0.provider == provider }
        } else {
            providerScoped = source
        }
        return filtered(source: providerScoped, containedIn: interval)
    }

    func metrics(filteredBy provider: SalesProviderType?, in interval: DateInterval? = nil, scopedToPlan: Bool = false) -> SalesMetrics {
        let source = scopedToPlan
            ? planScopedOrders(filteredBy: provider, in: interval)
            : allOrders(filteredBy: provider, in: interval)
        return SalesMetrics.compute(from: source)
    }

    private func filtered(source: [Order], containedIn interval: DateInterval?) -> [Order] {
        guard let interval else { return source }
        return source.filter { order in
            order.createdAt >= interval.start && order.createdAt <= interval.end
        }
    }

    /// Convenience for backward compat (onboarding checks this)
    var isConnected: Bool {
        isAnyConnected
    }

    // MARK: - Providers

    var lemonSqueezyProvider: LemonSqueezyProvider?
    var gumroadProvider: GumroadProvider?
    var stripeProvider: StripeProvider?
    let cache: CacheService
    var billingProviders: [SalesProviderType: BillingProvider] = [:]
    let archive: LemonHistory
    var savedHistory: [Order] = []
    var historyCount: Int { savedHistory.count }
    var isImportingHistory = false
    var historyMessage: String?
    private let now: () -> Date
    var isHistoryOnly: Bool { LemonHistory.isReadOnly(at: now()) }

    init(archive: LemonHistory = LemonHistory(), cache: CacheService = CacheService(),
         now: @escaping () -> Date = Date.init) {
        self.now = now
        self.cache = cache
        self.archive = archive
        applyLaunchBootstrapIfNeeded()

        if CommandLine.arguments.contains("--force-onboarding") {
            return
        }

        if CommandLine.arguments.contains("--demo") ||
            UserDefaults.standard.bool(forKey: "demo_mode") {
            DemoData.loadInto(manager: self, connectedProviders: demoConnectedProviders())
            return
        }
        isLemonSqueezyConnected = KeychainService.exists(account: KeychainService.lemonSqueezyAPIKey)
        isGumroadConnected = KeychainService.exists(account: KeychainService.gumroadAPIKey)
        isStripeConnected = KeychainService.exists(account: KeychainService.stripeAPIKey)
        configureProviders()
    }

    private func applyLaunchBootstrapIfNeeded() {
        let environment = ProcessInfo.processInfo.environment

        if let hasSeenWelcomeOverride = SalesSetupFlowPolicy.welcomeOverride(
            arguments: CommandLine.arguments,
            environment: environment
        ) {
            UserDefaults.standard.set(hasSeenWelcomeOverride, forKey: "hasSeenWelcome")
        }

        #if DEBUG
            seedProviderKey(
                from: environment["SANEAPPS_TEST_LEMONSQUEEZY_API_KEY_B64"],
                account: KeychainService.lemonSqueezyAPIKey
            )
            seedProviderKey(
                from: environment["SANEAPPS_TEST_GUMROAD_API_KEY_B64"],
                account: KeychainService.gumroadAPIKey
            )
            seedProviderKey(
                from: environment["SANEAPPS_TEST_STRIPE_API_KEY_B64"],
                account: KeychainService.stripeAPIKey
            )
        #endif
    }

    private func seedProviderKey(from encodedValue: String?, account: String) {
        guard let encodedValue,
              let data = Data(base64Encoded: encodedValue),
              let decoded = String(data: data, encoding: .utf8),
              !decoded.isEmpty
        else { return }

        KeychainService.save(string: decoded, account: account)
    }

    // MARK: - Configuration

    func configureProviders() {
        do {
            savedHistory = try archive.read()
        } catch {
            historyMessage = "Couldn’t open your saved history."
        }
        for type in SalesProviderType.billing {
            if let key = KeychainService.loadString(account: type.billingAccount) {
                billingProviders[type] = BillingProvider(providerType: type, apiKey: key)
            }
        }
        if let key = KeychainService.loadString(account: KeychainService.lemonSqueezyAPIKey) {
            lemonSqueezyProvider = LemonSqueezyProvider(apiKey: key)
        }
        if let key = KeychainService.loadString(account: KeychainService.gumroadAPIKey) {
            gumroadProvider = GumroadProvider(apiKey: key)
        }
        if let key = KeychainService.loadString(account: KeychainService.stripeAPIKey) {
            stripeProvider = StripeProvider(apiKey: key)
        }
    }

    // MARK: - Data Loading (Multi-Provider)

    func refresh() async {
        reevaluateProAccess()

        let demoLaunch = isDemoModeActive || CommandLine.arguments.contains("--demo")
        if demoLaunch && !hasLiveProviderAccess {
            error = .proRequired(feature: "Live sales tracking")
            reloadWidgets()
            return
        }
        if demoLaunch {
            // Paid or forced access must not replace the sample catalog with a live fetch.
            DemoData.loadInto(manager: self, connectedProviders: demoConnectedProviders())
            error = nil
            return
        }

        guard isAnyConnected else {
            error = .noAPIKey
            return
        }

        guard hasLiveProviderAccess else {
            error = .proRequired(feature: "Live sales tracking")
            reloadWidgets()
            return
        }

        isLoading = true
        error = nil

        var allOrders: [Order] = []
        var allProducts: [Product] = []
        var allStores: [Store] = []

        // Fetch from all connected providers concurrently
        await withTaskGroup(of: ProviderResult.self) { group in
            if !isHistoryOnly, let provider = lemonSqueezyProvider {
                group.addTask { await Self.fetchProvider(provider) }
            }
            if let provider = gumroadProvider {
                group.addTask { await Self.fetchProvider(provider) }
            }
            if let provider = stripeProvider {
                group.addTask { await Self.fetchProvider(provider) }
            }

            for provider in billingProviders.values {
                group.addTask { await Self.fetchProvider(provider) }
            }

            for await result in group {
                allOrders.append(contentsOf: result.orders)
                allProducts.append(contentsOf: result.products)
                if let store = result.store { allStores.append(store) }
                if let err = result.error {
                    // Store first error but don't stop other providers
                    if self.error == nil {
                        self.error = err
                    }
                }
            }
        }

        guard !isDemoModeActive, hasLiveProviderAccess else {
            isLoading = false
            return
        }
        let connected = Set(connectedProviders)
        allOrders.removeAll { !connected.contains($0.provider) }
        allProducts.removeAll { !connected.contains($0.provider) }
        allStores.removeAll { !connected.contains($0.provider) }
        if isHistoryOnly && isLemonSqueezyConnected {
            let previous = orders.isEmpty ? await cache.loadCachedOrders() ?? [] : orders
            allOrders += previous.filter { $0.provider == .lemonSqueezy }
        }

        guard !allOrders.isEmpty || !allProducts.isEmpty || !allStores.isEmpty || error == nil else {
            // A total provider failure should not wipe usable offline history.
            isLoading = false
            reloadWidgets()
            return
        }

        allOrders = LemonHistory.merge(saved: savedHistory, live: allOrders)
        if historyCount > 0 && !isImportingHistory && !isHistoryOnly {
            let updated = allOrders.filter { $0.provider == .lemonSqueezy }
            if updated != savedHistory {
                do {
                    try archive.save(updated)
                    savedHistory = updated
                } catch {
                    historyMessage = "Couldn’t update saved orders. Your previous history is unchanged."
                }
            }
        }
        orders = allOrders
        products = allProducts
        stores = allStores
        metrics = SalesMetrics.compute(from: allOrders)
        lastUpdated = Date()

        await cache.cacheSalesData(orders: allOrders, products: allProducts, stores: allStores)
        SharedStore.writeSalesSnapshot(from: allOrders)

        isLoading = false
        reloadWidgets()
    }

    func allowProviderConnection(_ provider: SalesProviderType) -> Bool {
        guard requiresProForProviderConnection(provider) else {
            return true
        }

        error = .proRequired(feature: "\(provider.displayName) live connection")
        return false
    }

    func exitDemoModeForLiveProviderConnection() {
        guard demoModeAccess || isDemoModeActive || UserDefaults.standard.bool(forKey: "demo_mode") else {
            return
        }

        UserDefaults.standard.set(false, forKey: "demo_mode")
        demoModeAccess = false
        isDemoModeActive = false
        clearLoadedSalesData()
    }

    /// Fetch all data from a single provider. Runs off MainActor.
    private nonisolated static func fetchProvider(_ provider: any OrderProvider) async -> ProviderResult {
        var result = ProviderResult()
        do {
            guard let provider = provider as? any SalesProvider else {
                result.orders = try await provider.fetchAllOrders()
                return result
            }
            async let fetchedOrders = provider.fetchAllOrders()
            async let fetchedProducts = provider.fetchProducts()
            async let fetchedStore = provider.fetchStore()

            let (orders, products, store) = try await (fetchedOrders, fetchedProducts, fetchedStore)
            result.orders = orders
            result.store = store

            // Fix product currencies: LS and Stripe products don't have currency in API,
            // so providers hardcode "USD". Replace with actual store currency.
            let storeCurrency = store.currency
            result.products = products.map { product in
                guard product.provider == .lemonSqueezy || product.provider == .stripe,
                      product.currency == "USD", storeCurrency != "USD"
                else { return product }
                var updated = product
                updated.currency = storeCurrency
                return updated
            }
        } catch {
            if let apiError = error as? SalesAPIError {
                result.error = apiError
            } else if error is DecodingError {
                result.error = .decodingError(underlying: error)
            } else {
                result.error = .networkError(underlying: error)
            }
        }
        return result
    }

    // MARK: - Helpers

    func removeProviderData(for provider: SalesProviderType) async {
        orders.removeAll { $0.provider == provider }
        if provider == .lemonSqueezy {
            orders = LemonHistory.merge(saved: savedHistory, live: orders)
        }
        products.removeAll { $0.provider == provider }
        stores.removeAll { $0.provider == provider }
        metrics = SalesMetrics.compute(from: orders)
        if !isAnyConnected {
            clearLoadedSalesData()
            await cache.clearCache()
        } else {
            await cache.cacheSalesData(orders: orders, products: products, stores: stores)
            SharedStore.writeSalesSnapshot(from: orders)
        }
    }

    private func clearLoadedSalesData() {
        orders = []
        products = []
        stores = []
        metrics = .empty
        lastUpdated = nil
        SharedStore.clearSharedSalesData()
    }

    // MARK: - Cache

    private func loadCachedData() {
        guard hasLiveProviderAccess else { return }
        Task {
            let cached = await cache.loadCachedOrders() ?? []
            guard hasLiveProviderAccess, !isDemoModeActive, orders.isEmpty else { return }
            if !cached.isEmpty || !savedHistory.isEmpty {
                orders = LemonHistory.merge(saved: savedHistory, live: cached)
                metrics = SalesMetrics.compute(from: orders)
                SharedStore.writeSalesSnapshot(from: orders)
            }
            if let cached = await cache.loadCachedProducts() {
                guard self.hasLiveProviderAccess else { return }
                products = cached
            }
            if let cached = await cache.loadCachedStore() {
                guard self.hasLiveProviderAccess else { return }
                stores = [cached]
            }
            lastUpdated = await cache.lastUpdated
        }
    }

    private func loadCachedDataIfNeeded() {
        guard !hasLoadedCachedData else { return }
        hasLoadedCachedData = true
        loadCachedData()
    }

    // MARK: - Search & Filter

    func filteredOrders(search: String, provider: SalesProviderType? = nil, in interval: DateInterval? = nil) -> [Order] {
        let result = planScopedOrders(filteredBy: provider, in: interval)
        guard !search.isEmpty else { return result }
        let query = search.lowercased()
        return result.filter {
            $0.customerName.lowercased().contains(query)
                || $0.customerEmail.lowercased().contains(query)
                || $0.productName.lowercased().contains(query)
                || ($0.identifier?.lowercased().contains(query) ?? false)
                || ($0.paymentMethod?.lowercased().contains(query) ?? false)
        }
    }

    func storeFor(_ provider: SalesProviderType) -> Store? {
        stores.first { $0.provider == provider }
    }

    // MARK: - Demo Mode

    func enableDemoMode() {
        UserDefaults.standard.set(true, forKey: "demo_mode")
        DemoData.loadInto(manager: self, connectedProviders: demoConnectedProviders())
        reloadWidgets()
    }

    func disableDemoMode() {
        UserDefaults.standard.set(false, forKey: "demo_mode")

        orders = []
        products = []
        stores = []
        metrics = .empty
        lastUpdated = nil

        isLemonSqueezyConnected = KeychainService.exists(account: KeychainService.lemonSqueezyAPIKey)
        isGumroadConnected = KeychainService.exists(account: KeychainService.gumroadAPIKey)
        isStripeConnected = KeychainService.exists(account: KeychainService.stripeAPIKey)
        configureProviders()

        Task {
            await cache.clearCache()
            if isAnyConnected {
                await refresh()
            } else {
                reloadWidgets()
            }
        }
    }

    func resetUnpaidLiveAccessToDemoIfNeeded(isPaidOrForced: Bool) {
        guard !isPaidOrForced else { return }

        let hasLiveState = hasStoredProviderCredentials || isAnyConnected || (!isDemoModeActive && (!orders.isEmpty || !products.isEmpty || !stores.isEmpty))
        guard hasLiveState else { return }

        paidProAccess = false
        forcedProAccess = false
        trialState = .notStarted
        SaneSalesTrialPolicy.reset()
        SaneSalesTrialPolicy.reset(defaults: UserDefaults.standard)
        SharedStore.setPaidProEnabled(false)
        isPro = demoModeAccess
        error = .proRequired(feature: "Live sales tracking")
        reloadWidgets()
    }

    static func resetUITestPersistentState(userDefaults: UserDefaults = .standard) {
        userDefaults.set(false, forKey: "demo_mode")
        userDefaults.set(false, forKey: "hasSeenWelcome")
        userDefaults.removeObject(forKey: "pendingSettingsRoute")
        userDefaults.removeObject(forKey: SaneSalesDateRangeStore.selectedRangeKey)
        userDefaults.removeObject(forKey: SaneSalesDateRangeStore.customStartKey)
        userDefaults.removeObject(forKey: SaneSalesDateRangeStore.customEndKey)
        SaneSalesTrialPolicy.reset(defaults: userDefaults)

        let sharedDefaults = SharedStore.userDefaults()
        SaneSalesTrialPolicy.reset(defaults: sharedDefaults)
        SharedStore.setPaidProEnabled(false, defaults: sharedDefaults)
        sharedDefaults.removeObject(forKey: SharedStore.proEnabledKey)
        sharedDefaults.removeObject(forKey: SharedStore.macOSWidgetsProEnabledKey)

        KeychainService.delete(account: KeychainService.lemonSqueezyAPIKey)
        KeychainService.delete(account: KeychainService.gumroadAPIKey)
        KeychainService.delete(account: KeychainService.stripeAPIKey)
        for type in SalesProviderType.billing { KeychainService.delete(account: type.billingAccount) }
    }

    func resetForUITests() {
        Self.resetUITestPersistentState()

        lemonSqueezyProvider = nil
        gumroadProvider = nil
        stripeProvider = nil
        billingProviders = [:]
        savedHistory = []

        isLemonSqueezyConnected = false
        isGumroadConnected = false
        isStripeConnected = false

        orders = []
        products = []
        stores = []
        metrics = .empty
        lastUpdated = nil
        error = nil
        isLoading = false
        trialState = .notStarted
        isDemoModeActive = false
        paidProAccess = false
        forcedProAccess = false
        demoModeAccess = false
        isPro = false

        Task { await cache.clearCache() }
        reloadWidgets()
    }

    func reloadWidgets() {
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    func demoConnectedProviders(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<SalesProviderType> {
        if let argument = arguments.first(where: { $0.hasPrefix("--demo-connected-provider=") }) {
            let rawValue = String(argument.dropFirst("--demo-connected-provider=".count))
            if let provider = SalesProviderType(rawValue: rawValue) {
                return [provider]
            }
        }

        if let environmentValue = environment["SANEAPPS_DEMO_CONNECTED_PROVIDERS"] {
            let providers = Set(
                environmentValue
                    .split(separator: ",")
                    .compactMap { SalesProviderType(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            )
            if !providers.isEmpty {
                return providers
            }
        }

        return Set(SalesProviderType.allCases)
    }
}

// MARK: - Provider Result

private struct ProviderResult {
    var orders: [Order] = []
    var products: [Product] = []
    var store: Store?
    var error: SalesAPIError?
}
