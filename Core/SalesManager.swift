import Foundation
import SwiftUI
#if canImport(WidgetKit)
    import WidgetKit
#endif

enum SalesSetupFlowPolicy {
    static let startupLoadingTimeout: TimeInterval = 4

    static func welcomeOverride(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool? {
        if arguments.contains("--force-onboarding") {
            return false
        }

        if arguments.contains("--skip-onboarding") || environment["SANEAPPS_SKIP_ONBOARDING"] == "1" {
            return true
        }

        return nil
    }

    static func hasUsableContent(ordersCount: Int, productsCount: Int) -> Bool {
        ordersCount > 0 || productsCount > 0
    }

    static func shouldTreatInitialRefreshFailureAsConnectionFailure(
        error: SalesAPIError?,
        ordersCount: Int,
        productsCount: Int
    ) -> Bool {
        error != nil && !hasUsableContent(ordersCount: ordersCount, productsCount: productsCount)
    }

    static func shouldShowStartupLoading(
        isWaitingForPurchaseState: Bool,
        hasTimedOut: Bool = false,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard welcomeOverride(arguments: arguments, environment: environment) == nil else {
            return false
        }

        return isWaitingForPurchaseState && !hasTimedOut
    }

    static func shouldShowInitialSetup(
        hasSeenWelcome: Bool,
        demoModeEnabled: Bool,
        hasConnectedProviders: Bool,
        hasAnyData: Bool,
        hasError: Bool,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if arguments.contains("--force-onboarding") {
            return true
        }

        if arguments.contains("--skip-onboarding") || environment["SANEAPPS_SKIP_ONBOARDING"] == "1" {
            return false
        }

        if arguments.contains("--demo") || demoModeEnabled {
            return false
        }

        guard hasSeenWelcome || hasConnectedProviders else {
            return true
        }

        if hasError && !hasAnyData {
            return true
        }

        return false
    }
}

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
    /// Goes up whenever a newer refresh starts or the data it would fill is dropped, so a slow
    /// answer can't bring back a disconnected store or replace the demo catalog.
    private var refreshGeneration = 0
    /// A disconnect dropped a running refresh, and the stores still connected need a new one.
    private var needsRefreshAfterDisconnect = false
    #if DEBUG
        /// Unit tests set this to answer a refresh without the network.
        var providersForTesting: [any SalesProvider]?
    #endif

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
        if hasLiveProviderAccess, !isShowingDemoData {
            loadCachedDataIfNeeded()
        }
    }

    /// Demo mode shows DemoData. The free build forces live access, so without this an
    /// old on-disk cache from a past live session replaced the demo catalog (17 Dec 2026).
    private var isShowingDemoData: Bool {
        demoModeAccess || isDemoModeActive || SalesStorage.preferences.bool(forKey: "demo_mode")
            || CommandLine.arguments.contains("--demo")
    }

    var isAnyConnected: Bool {
        isLemonSqueezyConnected || isGumroadConnected || isStripeConnected
    }

    /// Most common currency across all orders (falls back to store currency, then USD).
    var primaryCurrency: String {
        currency(filteredBy: nil)
    }

    /// The currency the totals of one store, or of all stores together, are counted in.
    func currency(filteredBy provider: SalesProviderType?) -> String {
        let store = stores.first { provider == nil || $0.provider == provider }
        return allOrders(filteredBy: provider).mainCurrency ?? store?.currency.uppercased() ?? "USD"
    }

    /// Says what a total leaves out. Nil for the usual seller, whose sales all share one currency.
    func otherCurrencyNote(filteredBy provider: SalesProviderType?, in interval: DateInterval? = nil) -> String? {
        let currency = currency(filteredBy: provider)
        let paid = planScopedOrders(filteredBy: provider, in: interval).filter { $0.status == .paid }
        let left = paid.count - paid.inCurrency(currency).count
        guard left > 0 else { return nil }
        return "\(currency) sales only. \(left) \(left == 1 ? "order" : "orders") in other currencies not counted."
    }

    var connectedProviders: [SalesProviderType] {
        var result: [SalesProviderType] = []
        if isLemonSqueezyConnected { result.append(.lemonSqueezy) }
        if isGumroadConnected { result.append(.gumroad) }
        if isStripeConnected { result.append(.stripe) }
        return result
    }

    var hasStoredProviderCredentials: Bool {
        KeychainService.exists(account: KeychainService.lemonSqueezyAPIKey) ||
            KeychainService.exists(account: KeychainService.gumroadAPIKey) ||
            KeychainService.exists(account: KeychainService.stripeAPIKey)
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
        SalesMetrics.compute(from: planScopedOrders, currency: primaryCurrency)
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
        return SalesMetrics.compute(from: source, currency: currency(filteredBy: provider))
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

    private var lemonSqueezyProvider: LemonSqueezyProvider?
    private var gumroadProvider: GumroadProvider?
    private var stripeProvider: StripeProvider?
    private let cache = CacheService()

    init() {
        applyLaunchBootstrapIfNeeded()

        if CommandLine.arguments.contains("--force-onboarding") {
            return
        }

        if CommandLine.arguments.contains("--demo") ||
            SalesStorage.preferences.bool(forKey: "demo_mode") {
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
            SalesStorage.preferences.set(hasSeenWelcomeOverride, forKey: "hasSeenWelcome")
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

    // MARK: - LemonSqueezy Key Management

    func setLemonSqueezyAPIKey(_ key: String, session: URLSession = .shared) async -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            error = .invalidAPIKey
            return false
        }

        guard allowProviderConnection(.lemonSqueezy) else {
            return false
        }

        let provider = LemonSqueezyProvider(apiKey: normalizedKey, session: session)
        do {
            let valid = try await provider.validateAPIKey(normalizedKey)
            // Cancel closed the sheet while the key was being checked: don't save it.
            guard !Task.isCancelled else { return false }
            if valid {
                exitDemoModeForLiveProviderConnection()
                KeychainService.save(string: normalizedKey, account: KeychainService.lemonSqueezyAPIKey)
                lemonSqueezyProvider = provider
                isLemonSqueezyConnected = true
                // The key is saved. Load its sales without holding the sheet open.
                Task { await refresh() }
                return true
            }
            error = .invalidAPIKey
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func removeLemonSqueezyAPIKey() {
        KeychainService.delete(account: KeychainService.lemonSqueezyAPIKey)
        lemonSqueezyProvider = nil
        isLemonSqueezyConnected = false
        Task {
            await removeProviderData(for: .lemonSqueezy)
            reloadWidgets()
        }
    }

    // MARK: - Gumroad Key Management

    func setGumroadAPIKey(_ key: String, session: URLSession = .shared) async -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            error = .invalidAPIKey
            return false
        }

        guard allowProviderConnection(.gumroad) else {
            return false
        }

        let provider = GumroadProvider(apiKey: normalizedKey, session: session)
        do {
            let valid = try await provider.validateAPIKey(normalizedKey)
            // Cancel closed the sheet while the key was being checked: don't save it.
            guard !Task.isCancelled else { return false }
            if valid {
                exitDemoModeForLiveProviderConnection()
                KeychainService.save(string: normalizedKey, account: KeychainService.gumroadAPIKey)
                gumroadProvider = provider
                isGumroadConnected = true
                // The key is saved. Load its sales without holding the sheet open.
                Task { await refresh() }
                return true
            }
            error = .invalidAPIKey
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func removeGumroadAPIKey() {
        KeychainService.delete(account: KeychainService.gumroadAPIKey)
        gumroadProvider = nil
        isGumroadConnected = false
        Task {
            await removeProviderData(for: .gumroad)
            reloadWidgets()
        }
    }

    // MARK: - Stripe Key Management

    func setStripeAPIKey(_ key: String, session: URLSession = .shared) async -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            error = .invalidAPIKey
            return false
        }

        guard allowProviderConnection(.stripe) else {
            return false
        }

        let provider = StripeProvider(apiKey: normalizedKey, session: session)
        do {
            let valid = try await provider.validateAPIKey(normalizedKey)
            // Cancel closed the sheet while the key was being checked: don't save it.
            guard !Task.isCancelled else { return false }
            if valid {
                exitDemoModeForLiveProviderConnection()
                KeychainService.save(string: normalizedKey, account: KeychainService.stripeAPIKey)
                stripeProvider = provider
                isStripeConnected = true
                // The key is saved. Load its sales without holding the sheet open.
                Task { await refresh() }
                return true
            }
            error = .invalidAPIKey
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func removeStripeAPIKey() {
        KeychainService.delete(account: KeychainService.stripeAPIKey)
        stripeProvider = nil
        isStripeConnected = false
        Task {
            await removeProviderData(for: .stripe)
            reloadWidgets()
        }
    }

    // MARK: - Data Loading (Multi-Provider)

    func refresh() async {
        guard let generation = beginRefresh() else { return }
        // Its own task, so leaving the screen that asked for it can't cancel it halfway.
        await Task { await loadFromProviders(generation: generation) }.value
    }

    /// Sets `isLoading` before anything waits, so a second caller sees that a refresh is running.
    private func beginRefresh() -> Int? {
        reevaluateProAccess()

        let demoLaunch = isDemoModeActive || CommandLine.arguments.contains("--demo")
        if demoLaunch && !hasLiveProviderAccess {
            error = .proRequired(feature: "Live sales tracking")
            reloadWidgets()
            return nil
        }
        if demoLaunch {
            // Paid or forced access must not replace the sample catalog with a live fetch.
            DemoData.loadInto(manager: self, connectedProviders: demoConnectedProviders())
            error = nil
            return nil
        }

        guard isAnyConnected else {
            error = .noAPIKey
            return nil
        }

        guard hasLiveProviderAccess else {
            error = .proRequired(feature: "Live sales tracking")
            reloadWidgets()
            return nil
        }

        refreshGeneration += 1
        needsRefreshAfterDisconnect = false
        isLoading = true
        error = nil
        return refreshGeneration
    }

    private func loadFromProviders(generation: Int) async {
        // Fetch from all connected providers concurrently
        let providers = activeProviders
        let results = await withTaskGroup(of: ProviderResult.self) { group in
            for provider in providers {
                group.addTask { await Self.fetchProvider(provider) }
            }
            var results: [ProviderResult] = []
            for await result in group {
                results.append(result)
            }
            return results
        }

        guard generation == refreshGeneration else { return }

        error = results.compactMap(\.error).first

        guard results.contains(where: { $0.error == nil }) else {
            // A total provider failure should not wipe usable offline history.
            isLoading = false
            reloadWidgets()
            return
        }

        let merged = LoadedSales(orders: orders, products: products, stores: stores).updated(with: results)
        let refreshedAt = Date()
        orders = merged.orders
        products = merged.products
        stores = merged.stores
        metrics = SalesMetrics.compute(from: merged.orders)
        lastUpdated = refreshedAt

        // A store that failed keeps its old orders, which may still hold amounts from before 1.3.14.
        await cache.cacheSalesData(
            orders: merged.orders, products: merged.products, stores: merged.stores,
            amountsAreCurrent: results.allSatisfy { $0.error == nil }
        )
        guard generation == refreshGeneration else { return }
        SharedStore.writeSalesSnapshot(from: merged.orders, lastUpdated: refreshedAt)

        isLoading = false
        reloadWidgets()
    }

    private var activeProviders: [any SalesProvider] {
        #if DEBUG
            if let providersForTesting { return providersForTesting }
        #endif
        let connected: [(any SalesProvider)?] = [lemonSqueezyProvider, gumroadProvider, stripeProvider]
        return connected.compactMap(\.self)
    }

    /// Drops the answer of a refresh that is still running.
    func discardRunningRefresh() {
        refreshGeneration += 1
        isLoading = false
    }

    private func allowProviderConnection(_ provider: SalesProviderType) -> Bool {
        guard requiresProForProviderConnection(provider) else {
            return true
        }

        error = .proRequired(feature: "\(provider.displayName) live connection")
        return false
    }

    private func exitDemoModeForLiveProviderConnection() {
        guard demoModeAccess || isDemoModeActive || SalesStorage.preferences.bool(forKey: "demo_mode") else {
            return
        }

        SalesStorage.preferences.set(false, forKey: "demo_mode")
        demoModeAccess = false
        isDemoModeActive = false
        clearLoadedSalesData()
    }

    /// Fetch all data from a single provider. Runs off MainActor.
    private nonisolated static func fetchProvider(_ provider: any SalesProvider) async -> ProviderResult {
        var result = ProviderResult(provider: provider.providerType)
        do {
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

    private func removeProviderData(for provider: SalesProviderType) async {
        if isLoading { needsRefreshAfterDisconnect = true }
        discardRunningRefresh()
        orders.removeAll { $0.provider == provider }
        products.removeAll { $0.provider == provider }
        stores.removeAll { $0.provider == provider }
        metrics = SalesMetrics.compute(from: orders)
        if !isAnyConnected {
            clearLoadedSalesData()
            await cache.clearCache()
        } else {
            let generation = refreshGeneration
            let syncedAt = lastUpdated ?? Date()
            await cache.cacheSalesData(
                orders: orders, products: products, stores: stores, updatedAt: syncedAt, amountsAreCurrent: false
            )
            guard generation == refreshGeneration else { return }
            SharedStore.writeSalesSnapshot(from: orders, lastUpdated: syncedAt)
            if needsRefreshAfterDisconnect { await refresh() }
        }
    }

    private func clearLoadedSalesData() {
        discardRunningRefresh()
        needsRefreshAfterDisconnect = false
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
            if let cached = await cache.loadCachedOrders() {
                guard self.hasLiveProviderAccess, !self.isShowingDemoData else { return }
                orders = cached
                metrics = SalesMetrics.compute(from: cached)
                // Widgets and the watch show the age of the last sync, not of this launch.
                if await cache.hasCurrentAmounts, let cachedAt = await cache.lastUpdated {
                    guard self.hasLiveProviderAccess, !self.isShowingDemoData else { return }
                    SharedStore.writeSalesSnapshot(from: cached, lastUpdated: cachedAt)
                }
            }
            if let cached = await cache.loadCachedProducts() {
                guard self.hasLiveProviderAccess, !self.isShowingDemoData else { return }
                products = cached
            }
            if let cached = await cache.loadCachedStore() {
                guard self.hasLiveProviderAccess, !self.isShowingDemoData else { return }
                stores = [cached]
            }
            // Left empty for data saved by 1.3.13 or earlier, so the app refreshes it at launch.
            lastUpdated = await cache.hasCurrentAmounts ? cache.lastUpdated : nil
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
        discardRunningRefresh()
        SalesStorage.preferences.set(true, forKey: "demo_mode")
        DemoData.loadInto(manager: self, connectedProviders: demoConnectedProviders())
        reloadWidgets()
    }

    func disableDemoMode() {
        SalesStorage.preferences.set(false, forKey: "demo_mode")
        discardRunningRefresh()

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
        SaneSalesTrialPolicy.reset(defaults: SalesStorage.preferences)
        SharedStore.setPaidProEnabled(false)
        isPro = demoModeAccess
        error = .proRequired(feature: "Live sales tracking")
        reloadWidgets()
    }

    static func resetUITestPersistentState() {
        guard SalesStorage.isIsolated else { return }
        let userDefaults = SalesStorage.preferences
        userDefaults.set(false, forKey: "demo_mode")
        userDefaults.set(false, forKey: "hasSeenWelcome")
        userDefaults.removeObject(forKey: "pendingSettingsRoute")
        userDefaults.removeObject(forKey: SaneSalesDateRangeStore.selectedRangeKey)
        userDefaults.removeObject(forKey: SaneSalesDateRangeStore.customStartKey)
        userDefaults.removeObject(forKey: SaneSalesDateRangeStore.customEndKey)
        SaneSalesTrialPolicy.reset(defaults: userDefaults)

        let sharedDefaults = SharedStore.userDefaults()
        CacheService.clearCache(in: userDefaults, shared: sharedDefaults)
        SaneSalesTrialPolicy.reset(defaults: sharedDefaults)
        SharedStore.setPaidProEnabled(false, defaults: sharedDefaults)
        sharedDefaults.removeObject(forKey: SharedStore.proEnabledKey)
        sharedDefaults.removeObject(forKey: SharedStore.macOSWidgetsProEnabledKey)

        KeychainService.delete(account: KeychainService.lemonSqueezyAPIKey)
        KeychainService.delete(account: KeychainService.gumroadAPIKey)
        KeychainService.delete(account: KeychainService.stripeAPIKey)
    }

    func resetForUITests() {
        guard SalesStorage.isIsolated else { return }
        Self.resetUITestPersistentState()
        discardRunningRefresh()

        lemonSqueezyProvider = nil
        gumroadProvider = nil
        stripeProvider = nil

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

        reloadWidgets()
    }

    private func reloadWidgets() {
        guard !SalesStorage.isIsolated else { return }
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
        #endif
        #if os(iOS)
            WatchSync.shared.sendLatest()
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

struct ProviderResult: Sendable {
    let provider: SalesProviderType
    var orders: [Order] = []
    var products: [Product] = []
    var store: Store?
    var error: SalesAPIError?
}

/// The sales on screen, and how a refresh changes them.
struct LoadedSales {
    var orders: [Order]
    var products: [Product]
    var stores: [Store]

    /// Takes the new data of each store that answered. A store that failed keeps what it had, so a
    /// short outage doesn't drop its sales from the totals. Stores no longer connected are left out.
    func updated(with results: [ProviderResult]) -> LoadedSales {
        var updated = LoadedSales(orders: [], products: [], stores: [])
        for result in results {
            if result.error == nil {
                updated.orders += result.orders
                updated.products += result.products
                if let store = result.store { updated.stores.append(store) }
            } else {
                updated.orders += orders.filter { $0.provider == result.provider }
                updated.products += products.filter { $0.provider == result.provider }
                updated.stores += stores.filter { $0.provider == result.provider }
            }
        }
        updated.orders.sort { $0.createdAt > $1.createdAt }
        return updated
    }
}
