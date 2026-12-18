import Foundation
import SaneUI
import Testing

@testable import SaneSales

struct SettingsSourceTests {
    @Test("macOS settings use shared SaneUI settings surfaces")
    func macSettingsUseSharedSaneUI() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let macSettingsSource = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/SaneSalesSettingsMacView.swift"),
            encoding: .utf8
        )

        #expect(macSettingsSource.contains("SaneSettingsContainer("))
        #expect(macSettingsSource.contains("CompactSection("))
        #expect(macSettingsSource.contains("LicenseSettingsView("))
        #expect(macSettingsSource.contains("SaneAboutView("))
        #expect(macSettingsSource.contains("SaneSparkleRow("))
        #expect(macSettingsSource.contains("SaneLoginItemToggle()"))
        #expect(macSettingsSource.contains("isAvailable: UpdateService.shared.isUpdateChannelEnabled"))
        #expect(macSettingsSource.contains("SaneLanguageSettingsRow("))
        #expect(macSettingsSource.contains("labels: SaneSalesSettingsCopy.aboutLabels"))
        #expect(macSettingsSource.contains("SaneSalesSettingsCopy.providersSectionTitle"))
        #expect(macSettingsSource.contains("SaneSalesSettingsCopy.snapshotSectionTitle"))
        #expect(macSettingsSource.contains("SaneSalesSettingsCopy.actionsSectionTitle"))
    }

    @Test("macOS menu bar revenue stays gated to Pro access")
    func macMenuBarRevenueStaysGatedToProAccess() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appSource = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/SaneSalesMacApp.swift"),
            encoding: .utf8
        )
        let macSettingsSource = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/SaneSalesSettingsMacView.swift"),
            encoding: .utf8
        )

        #expect(appSource.contains("private var effectiveShowRevenueInMenuBar: Bool"))
        #expect(appSource.contains("manager.hasLiveProviderAccess && showRevenueInMenuBar"))
        #expect(appSource.contains("showRevenue: effectiveShowRevenueInMenuBar"))
        #expect(appSource.contains("menuBarManager?.setShowRevenue(effectiveShowRevenueInMenuBar)"))
        #expect(macSettingsSource.contains("if manager.hasLiveProviderAccess"))
        #expect(macSettingsSource.contains("SaneSalesSettingsCopy.showRevenueInMenuBarLabel"))
    }

    @Test("SaneSales settings source avoids legacy mail and local updater drift")
    func settingsSourceRemovesLegacyDrift() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let settingsSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/SettingsView.swift"),
            encoding: .utf8
        )
        let directSupportSource = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/DirectDistributionSupport.swift"),
            encoding: .utf8
        )

        #expect(!settingsSource.contains("mailto:hi@saneapps.com"))
        #expect(!settingsSource.contains("Read-only merchant data"))
        #expect(!directSupportSource.contains("struct SaneSparkleRow"))
    }

    @Test("SaneSales direct license copy uses the standardized labels")
    func directLicenseCopyUsesStandardLabels() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let source = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/DirectDistributionSupport.swift"),
            encoding: .utf8
        )

        #expect(source.contains("alternateUnlockLabel: \"Donate\""))
        #expect(source.contains("alternateEntryLabel: \"Enter License Key\""))
        #expect(source.contains("accessManagementLabel: \"Deactivate Pro\""))
    }

    @Test("Primary app plists opt into Apple app-language settings")
    func appPlistsOptIntoLanguageSettings() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let macInfo = try String(
            contentsOf: projectRoot.appendingPathComponent("SaneSales/Info.plist"),
            encoding: .utf8
        )
        let iosInfo = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Info.plist"),
            encoding: .utf8
        )

        #expect(macInfo.contains("<key>UIPrefersShowingLanguageSettings</key>"))
        #expect(iosInfo.contains("<key>UIPrefersShowingLanguageSettings</key>"))
    }

    @Test("macOS settings navigation uses queued routing instead of timer delays")
    func macSettingsNavigationUsesQueuedRouting() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appSource = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/SaneSalesMacApp.swift"),
            encoding: .utf8
        )
        let menuSource = try String(
            contentsOf: projectRoot.appendingPathComponent("macOS/MenuBarManager.swift"),
            encoding: .utf8
        )
        let contentSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/ContentView.swift"),
            encoding: .utf8
        )

        #expect(appSource.contains("final class SettingsTabNavigationStorage"))
        #expect(appSource.contains("SettingsTabNavigationStorage.shared.requestShowSettingsTab()"))
        #expect(appSource.contains("SettingsTabNavigationStorage.shared.requestShowSettingsTab(.license)"))
        #expect(appSource.contains("SettingsTabNavigationStorage.shared.requestShowSettingsTab(.about)"))
        #expect(!appSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.1)"))
        #expect(menuSource.contains("SettingsTabNavigationStorage.shared.requestShowSettingsTab()"))
        #expect(menuSource.contains("SettingsTabNavigationStorage.shared.requestShowSettingsTab(.license)"))
        #expect(menuSource.contains("SettingsTabNavigationStorage.shared.requestShowSettingsTab(.about)"))
        #expect(!menuSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.15)"))
        #expect(contentSource.contains("SettingsTabNavigationStorage.shared.consumePendingRequest()"))
        #expect(contentSource.contains("SettingsTabNavigationStorage.shared.markRequestHandled()"))
    }

    @Test("In-app settings routes avoid timer-based follow-up notifications")
    func inAppSettingsRoutesAvoidTimerBasedNotifications() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let dashboardSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/DashboardView.swift"),
            encoding: .utf8
        )
        let ordersSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/OrdersListView.swift"),
            encoding: .utf8
        )
        let productsSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/ProductsView.swift"),
            encoding: .utf8
        )
        let settingsSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/SettingsView.swift"),
            encoding: .utf8
        )
        let contentSource = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/ContentView.swift"),
            encoding: .utf8
        )

        #expect(!dashboardSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.05)"))
        #expect(!dashboardSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.15)"))
        #expect(!ordersSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.05)"))
        #expect(!ordersSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.12)"))
        #expect(!productsSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.05)"))
        #expect(!productsSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.12)"))
        #expect(!settingsSource.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 0.1)"))
        #expect(!dashboardSource.contains(".showSettingsProviderSetup"))
        #expect(!ordersSource.contains(".showSettingsProviderSetup"))
        #expect(!productsSource.contains(".showSettingsProviderSetup"))
        #expect(!settingsSource.contains(".showSettingsProviderSetup"))
        #expect(!contentSource.contains("showSettingsProviderSetup"))
        #expect(dashboardSource.contains("DispatchQueue.main.async"))
        #expect(ordersSource.contains("DispatchQueue.main.async"))
        #expect(productsSource.contains("DispatchQueue.main.async"))
        #expect(settingsSource.contains("DispatchQueue.main.async"))
    }

    @Test("Orders empty state distinguishes connected empty ranges from provider setup")
    func ordersEmptyStateDistinguishesConnectedEmptyRange() {
        let disconnected = OrdersEmptyStateCopy.make(
            isConnected: false,
            isPro: false,
            cachedOrderCount: 0,
            rangeLabel: "Today"
        )
        let connectedRangeEmpty = OrdersEmptyStateCopy.make(
            isConnected: true,
            isPro: true,
            cachedOrderCount: 479,
            rangeLabel: "Today"
        )

        #expect(disconnected.title == "No Orders Yet")
        #expect(disconnected.message.contains("Connect a provider"))
        #expect(connectedRangeEmpty.title == "No Orders in Range")
        #expect(!connectedRangeEmpty.message.contains("Connect a provider"))
        #expect(connectedRangeEmpty.message.contains("479 cached orders"))
        #expect(connectedRangeEmpty.secondaryActionTitle == "Show All Orders")
    }

    @Test("Orders empty state can clear a provider filter with no matching orders")
    func ordersEmptyStateCanClearProviderFilterWithNoMatchingOrders() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/OrdersListView.swift"),
            encoding: .utf8
        )

        #expect(source.contains("Show All Providers"))
        #expect(source.contains("providerFilter = nil"))
        #expect(source.contains("availableOrderCountForEmptyState"))
    }

    @Test("CSV export sheet is built from the exported file, never empty")
    func csvExportSheetIsBuiltFromTheExportedFile() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        // 17 Dec 2026: .sheet(isPresented:) with `if let url = exportURL` showed an empty
        // box on the Mac after Export. The sheet must be driven by the exported file.
        for path in ["iOS/Views/SettingsView.swift", "macOS/SaneSalesSettingsMacView.swift"] {
            let source = try String(contentsOf: projectRoot.appendingPathComponent(path), encoding: .utf8)
            #expect(source.contains(".sheet(item: $exportedCSV) { file in"), "\(path)")
            #expect(!source.contains("showExportSheet"), "\(path)")
            #expect(!source.contains("if let url = exportURL"), "\(path)")
        }
    }

    @Test("Products donut speaks its center: Total or the selected product")
    func productsDonutSpeaksItsCenter() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: projectRoot.appendingPathComponent("iOS/Views/ProductsView.swift"),
            encoding: .utf8
        )

        #expect(source.contains(".accessibilityValue(donutCenterAccessibilityValue)"))
        #expect(source.contains(".accessibilityIdentifier(\"products.revenueChart\")"))
        #expect(source.contains("return \"Total, \\(formatCents(totalRevenue))\""))
        #expect(source.contains("\\(selected.orderCount) sales\""))
    }

    @Test("Customer UI proof records observed clicks, not manifest plans")
    func customerUIProofRecordsObservedClicksNotManifestPlans() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: projectRoot.appendingPathComponent("scripts/customer_ui_action_sweep.rb"),
            encoding: .utf8
        )

        // 17 Dec 2026: the old runner copied manifest rows into the click transcript and
        // appended text to fixture PNGs to make them unique. The release gate rejects both.
        #expect(source.contains("customer_ui_ax_driver.swift"))
        #expect(source.contains("execute_driver_plan!"))
        #expect(source.contains("verify_unique_visual_artifacts!"))
        #expect(source.contains("run_widget_visual_proof!"))
        #expect(!source.contains("SaneSales customer UI proof: #{id}"))
        #expect(!source.contains("screenshots.fetch(index % screenshots.length)"))
    }

    @Test("iPhone tabs leave the tab bar space to the system")
    func iPhoneTabsDoNotReserveTabBarSpaceTwice() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("iOS/Views")

        for file in ["DashboardView.swift", "OrdersListView.swift", "ProductsView.swift", "SettingsView.swift"] {
            let source = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            #expect(!source.contains("floatingTabBarClearance"), "\(file) pads for the tab bar again, which draws a black band over the last rows")
        }
    }
}
