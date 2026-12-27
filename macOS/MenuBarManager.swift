import AppKit
import Combine
import SaneUI
import SwiftUI

@MainActor
enum SaneSalesContextMenu {
    struct Actions {
        let open: Selector
        let refresh: Selector
        let settings: Selector
        let license: Selector
        let checkForUpdates: Selector?
        let rateApp: Selector
        let about: Selector
        let quit: Selector
    }

    static func make(
        target: AnyObject,
        actions: Actions,
        configureCheckForUpdates: ((NSMenuItem) -> Void)?
    ) -> NSMenu {
        let menu = NSMenu()

        menu.addItem(SaneStandardMenu.openAppItem(
            appName: "SaneSales",
            target: target,
            action: actions.open
        ))

        menu.addItem(SaneStandardMenu.item(
            title: "Refresh",
            target: target,
            action: actions.refresh
        ))

        menu.addItem(.separator())

        SaneStandardMenu.addCoreUtilityItems(
            to: menu,
            appName: "SaneSales",
            target: target,
            settingsAction: actions.settings,
            licenseAction: actions.license,
            checkForUpdatesAction: actions.checkForUpdates,
            configureCheckForUpdates: configureCheckForUpdates,
            aboutAndBugReportAction: actions.about,
            quitAction: actions.quit,
            settingsKeyEquivalent: ""
        )

        // The shared menu always adds License. The App Store build has no License tab to open.
        #if APP_STORE
            removeLicenseItem(from: menu, action: actions.license)
        #endif

        // Add Rate SaneSales item before Quit
        let rateItem = SaneStandardMenu.item(
            title: "Rate SaneSales…",
            target: target,
            action: actions.rateApp
        )
        // Insert before the last separator + quit
        if let quitIndex = menu.items.lastIndex(where: { $0.action == actions.quit }) {
            menu.insertItem(rateItem, at: max(0, quitIndex - 1))
        } else {
            menu.addItem(rateItem)
        }

        return menu
    }

    static func removeLicenseItem(from menu: NSMenu, action: Selector) {
        menu.items.filter { $0.action == action }.forEach(menu.removeItem)
    }
}

@MainActor
final class MenuBarManager: NSObject {
    private var statusItem: NSStatusItem?
    private weak var salesManager: SalesManager?
    private var showRevenue: Bool
    private var dayChange: AnyCancellable?

    init(salesManager: SalesManager, showRevenue: Bool) {
        self.salesManager = salesManager
        self.showRevenue = showRevenue
        super.init()
        setupMenuBar()
        // Without this the menu bar kept showing yesterday's total after midnight.
        dayChange = NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTitle() }
            }
    }

    func tearDown() {
        dayChange = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = item.button {
            let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            let image = NSImage(systemSymbolName: SFSymbols.coin, accessibilityDescription: "SaneSales")?
                .withSymbolConfiguration(config)
                ?? NSImage(systemSymbolName: SFSymbols.coinFallback, accessibilityDescription: "SaneSales")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            updateTitle()
        }

        statusItem = item
    }

    func updateTitle() {
        guard let button = statusItem?.button else { return }

        if showRevenue, let manager = salesManager {
            let currency = manager.primaryCurrency
            let revenue = Decimal(SalesMetrics.revenueToday(from: manager.orders, currency: currency)) / 100
            button.title = " " + revenue.formatted(.currency(code: currency))
        } else {
            button.title = ""
        }
    }

    func setShowRevenue(_ show: Bool) {
        showRevenue = show
        updateTitle()
    }

    // MARK: - Click Handling

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }

        if event.type == .rightMouseUp {
            showMenu()
        } else {
            activateWindow()
        }
    }

    private func activateWindow() {
        WindowActionStorage.shared.showMainWindow()
    }

    private func showMenu() {
        let menu = SaneSalesContextMenu.make(
            target: self,
            actions: .init(
                open: #selector(menuShowWindow),
                refresh: #selector(menuRefresh),
                settings: #selector(menuOpenSettings),
                license: #selector(menuOpenLicense),
                checkForUpdates: directUpdateAction,
                rateApp: #selector(menuRateApp),
                about: #selector(menuOpenAbout),
                quit: #selector(menuQuit)
            ),
            configureCheckForUpdates: directUpdateConfigurator
        )

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        // Clear menu so left-click still activates the window
        statusItem?.menu = nil
    }

    // MARK: - Menu Actions

    @objc private func menuShowWindow() {
        WindowActionStorage.shared.showMainWindow()
    }

    @objc private func menuRefresh() {
        guard let manager = salesManager else { return }
        Task { await manager.refresh() }
    }

    #if !APP_STORE
        private var directUpdateAction: Selector? {
            #selector(menuCheckForUpdates)
        }

        private var directUpdateConfigurator: ((NSMenuItem) -> Void)? {
            { [weak self] item in
                self?.configureUpdateItem(item)
            }
        }

        private func configureUpdateItem(_ item: NSMenuItem) {
            let updateService = UpdateService.shared
            item.isEnabled = updateService.isUpdateChannelEnabled
            item.toolTip = updateService.isUpdateChannelEnabled ? nil : updateService.updateUnavailableStatus
        }

        @objc private func menuCheckForUpdates() {
            UpdateService.shared.checkForUpdates()
        }
    #else
        private var directUpdateAction: Selector? { nil }
        private var directUpdateConfigurator: ((NSMenuItem) -> Void)? { nil }
    #endif

    @objc private func menuOpenSettings() {
        SettingsTabNavigationStorage.shared.requestShowSettingsTab()
    }

    @objc private func menuOpenLicense() {
        SettingsTabNavigationStorage.shared.requestShowSettingsTab(.licenseOrGeneral)
    }

    @objc private func menuOpenAbout() {
        SettingsTabNavigationStorage.shared.requestShowSettingsTab(.about)
    }

    @objc private func menuRateApp() {
        NSWorkspace.shared.open(ReviewPromptManager.appStoreReviewURL)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
