import Foundation

/// Defines the free vs Pro feature split for SaneSales.
/// This replaces the previous all-free model with a freemium IAP model.
enum SaneSalesEntitlementPolicy {
    // MARK: - Feature Definitions

    /// Features available in the free tier.
    enum FreeFeature: String, CaseIterable {
        case demoMode = "Demo Mode"
        case singleProvider = "Single Provider Connection"
        case todayRevenue = "Today's Revenue"
        case recentOrders = "Recent Orders (Last 20)"
        case basicProducts = "Product List"

        var description: String {
            switch self {
            case .demoMode:
                "Explore with sample data"
            case .singleProvider:
                "Connect one provider (LemonSqueezy, Gumroad, or Stripe)"
            case .todayRevenue:
                "See today's revenue at a glance"
            case .recentOrders:
                "View your 20 most recent orders"
            case .basicProducts:
                "See your product catalog"
            }
        }
    }

    /// Features requiring Pro unlock.
    enum ProFeature: String, CaseIterable {
        case multipleProviders = "Multiple Providers"
        case charts = "Revenue Charts"
        case fullOrderHistory = "Full Order History"
        case csvExport = "CSV Export"
        case menuBar = "Menu Bar"
        case widgets = "Widgets"
        case customDateRanges = "Custom Date Ranges"
        case allTimeRevenue = "All-Time Revenue"

        var description: String {
            switch self {
            case .multipleProviders:
                "Connect LemonSqueezy, Gumroad, and Stripe simultaneously"
            case .charts:
                "Visualize revenue trends with interactive charts"
            case .fullOrderHistory:
                "Browse and search all your orders"
            case .csvExport:
                "Export sales data as CSV for spreadsheets"
            case .menuBar:
                "Quick revenue glance from your menu bar"
            case .widgets:
                "Revenue widgets for Desktop, Notification Center, and Watch"
            case .customDateRanges:
                "7-day, 30-day, and custom date range analysis"
            case .allTimeRevenue:
                "See your complete revenue history"
            }
        }

        var icon: String {
            switch self {
            case .multipleProviders: "link.badge.plus"
            case .charts: "chart.line.uptrend.xyaxis"
            case .fullOrderHistory: "list.bullet.rectangle"
            case .csvExport: "tablecells"
            case .menuBar: "menubar.rectangle"
            case .widgets: "widget.small"
            case .customDateRanges: "calendar"
            case .allTimeRevenue: "chart.bar.fill"
            }
        }
    }

    // MARK: - Access Checks

    /// Maximum number of providers in free tier.
    static let freeProviderLimit = 1

    /// Maximum number of orders visible in free tier.
    static let freeOrderLimit = 20

    /// Check if a feature requires Pro.
    static func requiresPro(_ feature: ProFeature) -> Bool {
        true // All ProFeatures require Pro
    }

    /// Check if connecting an additional provider requires Pro.
    static func requiresProForProvider(currentConnectedCount: Int) -> Bool {
        currentConnectedCount >= freeProviderLimit
    }

    /// Check if viewing orders beyond the free limit requires Pro.
    static func requiresProForOrderIndex(_ index: Int) -> Bool {
        index >= freeOrderLimit
    }

    /// Check if a date range requires Pro.
    static func requiresProForRange(_ range: TimeRange) -> Bool {
        switch range {
        case .today:
            false
        case .sevenDays, .thirtyDays, .allTime, .custom:
            true
        }
    }

    // MARK: - Entitlement Sources

    /// Sources of Pro entitlement (for display/debugging).
    enum EntitlementSource: String {
        case storeKitPurchase = "App Store Purchase"
        case grandfathered = "Grandfathered (Pre-Free Transition)"
        case legacyLicenseKey = "License Key"
        case forcedProMode = "Developer Override"
    }

    /// Determine the source of Pro entitlement.
    static func entitlementSource(
        hasPurchased: Bool,
        isGrandfathered: Bool,
        hasLicenseKey: Bool,
        isForced: Bool
    ) -> EntitlementSource? {
        if isForced { return .forcedProMode }
        if hasPurchased { return .storeKitPurchase }
        if isGrandfathered { return .grandfathered }
        if hasLicenseKey { return .legacyLicenseKey }
        return nil
    }
}

// MARK: - TimeRange Extension

extension TimeRange {
    /// Whether this range requires Pro access.
    var requiresPro: Bool {
        SaneSalesEntitlementPolicy.requiresProForRange(self)
    }
}
