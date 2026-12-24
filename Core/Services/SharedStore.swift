import Foundation

/// A test launch gets two private defaults domains. Neither may fall back to
/// the app or widget domain, even if the test runner cannot create a suite.
enum SalesStorage {
    static func needsIsolation(
        arguments: [String], environment: [String: String], hosted: Bool
    ) -> Bool {
        hosted || arguments.contains("--uitest-reset") || arguments.contains("--uitest-isolated")
            || environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["SANEAPPS_TEST_LEMONSQUEEZY_API_KEY_B64"] != nil
            || environment["SANEAPPS_TEST_GUMROAD_API_KEY_B64"] != nil
            || environment["SANEAPPS_TEST_STRIPE_API_KEY_B64"] != nil
            || (arguments.contains("--demo") && (
                arguments.contains("--sane-no-keychain") || environment["SANEAPPS_DISABLE_KEYCHAIN"] == "1"
            ))
    }

    static let isIsolated = needsIsolation(
        arguments: CommandLine.arguments,
        environment: ProcessInfo.processInfo.environment,
        hosted: NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.processName == "xctest"
    )

    // UserDefaults is thread-safe. The references are immutable so views and
    // the cache actor observe the same two domains for the life of the test.
    private final class Domains: @unchecked Sendable {
        let app: UserDefaults
        let widgets: UserDefaults
        private let prefix = "com.sanesales.testing." + UUID().uuidString

        init() {
            guard let app = UserDefaults(suiteName: prefix + ".app"),
                  let widgets = UserDefaults(suiteName: prefix + ".widgets") else {
                preconditionFailure("Isolated sales preferences unavailable")
            }
            self.app = app
            self.widgets = widgets
        }

        func discard() {
            app.removePersistentDomain(forName: prefix + ".app")
            widgets.removePersistentDomain(forName: prefix + ".widgets")
        }
    }

    private static let domains: Domains? = {
        guard isIsolated else { return nil }
        let domains = Domains()
        atexit { SalesStorage.domains?.discard() }
        return domains
    }()

    static var preferences: UserDefaults { domains?.app ?? .standard }
    static var testWidgets: UserDefaults? { domains?.widgets }
}

enum SharedStore {
    static let appGroupID = "group.com.sanesales.app"

    static let salesSnapshotKey = "sales_snapshot"
    static let cachedOrdersKey = "cached_orders"
    static let cachedProductsKey = "cached_products"
    static let cachedStoreKey = "cached_store"
    static let cacheLastUpdatedKey = "cache_last_updated"
    static let cacheHasCurrentAmountsKey = "cache_has_current_amounts"
    static let proEnabledKey = "pro_enabled"
    static let macOSWidgetsProEnabledKey = "macos_widgets_pro_enabled"
    static let paidProEnabledKey = "paid_pro_enabled"
    static let macOSWidgetsPaidProEnabledKey = "macos_widgets_paid_pro_enabled"

    static func userDefaults() -> UserDefaults {
        SalesStorage.testWidgets ?? UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static func isProEnabled(defaults: UserDefaults = userDefaults()) -> Bool {
        true
    }

    static func setPaidProEnabled(_ enabled: Bool, defaults: UserDefaults = userDefaults()) {
        defaults.set(enabled, forKey: paidProEnabledKey)
        defaults.set(enabled, forKey: macOSWidgetsPaidProEnabledKey)
        defaults.set(enabled, forKey: proEnabledKey)
        defaults.set(enabled, forKey: macOSWidgetsProEnabledKey)
    }

    static func writeSalesSnapshot(
        from orders: [Order],
        lastUpdated: Date = Date(),
        defaults: UserDefaults = userDefaults()
    ) {
        let snapshot = SharedSalesSnapshot.make(from: orders, lastUpdated: lastUpdated)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: salesSnapshotKey)
        defaults.set(snapshot.lastUpdated.timeIntervalSince1970, forKey: cacheLastUpdatedKey)
    }

    static func loadSalesSnapshot(defaults: UserDefaults = userDefaults()) -> SharedSalesSnapshot? {
        guard let data = defaults.data(forKey: salesSnapshotKey) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(SharedSalesSnapshot.self, from: data) else {
            defaults.removeObject(forKey: salesSnapshotKey)
            return nil
        }
        return snapshot
    }

    static func clearSharedSalesData(defaults: UserDefaults = userDefaults()) {
        defaults.removeObject(forKey: salesSnapshotKey)
        defaults.removeObject(forKey: cachedOrdersKey)
        defaults.removeObject(forKey: cachedProductsKey)
        defaults.removeObject(forKey: cachedStoreKey)
        defaults.removeObject(forKey: cacheLastUpdatedKey)
    }

    static func clearLegacyRawCache(defaults: UserDefaults = userDefaults()) {
        defaults.removeObject(forKey: cachedOrdersKey)
        defaults.removeObject(forKey: cachedProductsKey)
        defaults.removeObject(forKey: cachedStoreKey)
    }
}

struct SharedSalesSnapshot: Codable, Equatable, Sendable {
    let todayRevenue: Int
    let todayOrders: Int
    let thirtyDayRevenue: Int
    let thirtyDayOrders: Int
    let monthRevenue: Int
    let monthOrders: Int
    let allTimeRevenue: Int
    let allTimeOrders: Int
    let currency: String
    let providerRows: [SharedProviderSalesRow]
    let recentRows: [SharedRecentSaleRow]
    let lastUpdated: Date

    static func make(from orders: [Order], lastUpdated: Date) -> SharedSalesSnapshot {
        let metrics = SalesMetrics.compute(from: orders)
        let currency = orders.mainCurrency ?? "USD"
        let paidOrders = orders.filter { $0.status == .paid }
        let providerRows = Dictionary(grouping: paidOrders, by: \.provider)
            .map { provider, providerOrders in
                let currency = providerOrders.mainCurrency ?? "USD"
                let counted = providerOrders.inCurrency(currency)
                return SharedProviderSalesRow(
                    provider: provider,
                    orderCount: counted.count,
                    revenueCents: counted.reduce(0) { $0 + $1.netTotal },
                    currency: currency
                )
            }
            .sorted { $0.revenueCents > $1.revenueCents }

        let recentRows = orders
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(15)
            .map {
                SharedRecentSaleRow(
                    productName: $0.productName,
                    provider: $0.provider,
                    amountCents: $0.netTotal,
                    currency: $0.currency,
                    createdAt: $0.createdAt
                )
            }

        return SharedSalesSnapshot(
            todayRevenue: metrics.todayRevenue,
            todayOrders: metrics.todayOrders,
            thirtyDayRevenue: metrics.thirtyDayRevenue,
            thirtyDayOrders: metrics.thirtyDayOrders,
            monthRevenue: metrics.monthRevenue,
            monthOrders: metrics.monthOrders,
            allTimeRevenue: metrics.allTimeRevenue,
            allTimeOrders: metrics.allTimeOrders,
            currency: currency,
            providerRows: providerRows,
            recentRows: recentRows,
            lastUpdated: lastUpdated
        )
    }

    /// The same summary read on a later day. Until the next sync, a new day or month starts at zero
    /// instead of showing yesterday's sales as today's.
    func asOf(_ now: Date, calendar: Calendar = .current) -> SharedSalesSnapshot {
        let newDay = !calendar.isDate(lastUpdated, inSameDayAs: now)
        let newMonth = !calendar.isDate(lastUpdated, equalTo: now, toGranularity: .month)
        guard newDay, now > lastUpdated else { return self }
        return SharedSalesSnapshot(
            todayRevenue: 0,
            todayOrders: 0,
            thirtyDayRevenue: thirtyDayRevenue,
            thirtyDayOrders: thirtyDayOrders,
            monthRevenue: newMonth ? 0 : monthRevenue,
            monthOrders: newMonth ? 0 : monthOrders,
            allTimeRevenue: allTimeRevenue,
            allTimeOrders: allTimeOrders,
            currency: currency,
            providerRows: providerRows,
            recentRows: recentRows,
            lastUpdated: lastUpdated
        )
    }
}

struct SharedProviderSalesRow: Codable, Equatable, Sendable {
    let provider: SalesProviderType
    let orderCount: Int
    let revenueCents: Int
    let currency: String
}

struct SharedRecentSaleRow: Codable, Equatable, Sendable {
    let productName: String
    let provider: SalesProviderType
    let amountCents: Int
    let currency: String
    let createdAt: Date
}
