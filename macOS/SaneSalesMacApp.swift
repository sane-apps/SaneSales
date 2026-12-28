import AppKit
import SaneUI
import StoreKit
import SwiftUI
#if !APP_STORE
    import Sparkle
#endif

#if os(macOS)

    @MainActor
    final class WindowActionStorage {
        static let shared = WindowActionStorage()
        var openWindow: ((String) -> Void)?
        weak var mainWindow: NSWindow?

        func capture(_ action: OpenWindowAction) {
            openWindow = { id in
                action(id: id)
            }
        }

        func captureMainWindow(_ window: NSWindow?) {
            guard let window, window.canBecomeMain, !window.isSheet else { return }
            mainWindow = window
        }

        func showMainWindow() {
            let candidateWindow = mainWindow ?? NSApp.windows.first(where: {
                $0.canBecomeMain &&
                    !$0.isSheet &&
                    ($0.identifier?.rawValue.contains("main") == true || !$0.title.isEmpty)
            })

            if let candidateWindow {
                if candidateWindow.isMiniaturized {
                    candidateWindow.deminiaturize(nil)
                }
                candidateWindow.makeKeyAndOrderFront(nil)
                mainWindow = candidateWindow
            } else {
                openWindow?("main")
            }

            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @MainActor
    final class SettingsTabNavigationStorage {
        static let shared = SettingsTabNavigationStorage()
        private var pendingShowSettingsTab: SaneSalesSettingsTab?

        func requestShowSettingsTab(_ tab: SaneSalesSettingsTab = .general) {
            pendingShowSettingsTab = tab
            WindowActionStorage.shared.showMainWindow()

            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .showSettingsTab, object: tab)
            }
        }

        func consumePendingRequest() -> SaneSalesSettingsTab? {
            let tab = pendingShowSettingsTab
            pendingShowSettingsTab = nil
            return tab
        }

        func markRequestHandled() {
            pendingShowSettingsTab = nil
        }
    }

    // MARK: - Update Service

    #if !APP_STORE
        @MainActor
        class UpdateService: NSObject, ObservableObject {
            static let shared = UpdateService()
            nonisolated static let releaseBundleIdentifier = "com.sanesales.app"
            private var updaterController: SPUStandardUpdaterController?
            private let updateEligibility: SaneUpdateEligibility

            override init() {
                updateEligibility = Self.sparkleUpdateEligibility(
                    bundleIdentifier: Bundle.main.bundleIdentifier,
                    bundlePath: Bundle.main.bundlePath
                )
                super.init()
                guard !SalesStorage.isIsolated, updateEligibility.canUseInAppUpdates else {
                    return
                }
                updaterController = SPUStandardUpdaterController(
                    startingUpdater: true,
                    updaterDelegate: nil,
                    userDriverDelegate: nil
                )
                normalizeUpdateCheckFrequency()
            }

            func checkForUpdates() {
                guard updateEligibility.canUseInAppUpdates else {
                    NSSound.beep()
                    return
                }
                updaterController?.checkForUpdates(nil)
            }

            var automaticallyChecksForUpdates: Bool {
                get {
                    updateEligibility.canUseInAppUpdates && (updaterController?.updater.automaticallyChecksForUpdates ?? false)
                }
                set {
                    guard updateEligibility.canUseInAppUpdates else { return }
                    updaterController?.updater.automaticallyChecksForUpdates = newValue
                }
            }

            var updateCheckFrequency: SaneSparkleCheckFrequency {
                get {
                    let interval = updaterController?.updater.updateCheckInterval ?? SaneSparkleCheckFrequency.daily.interval
                    return SaneSparkleCheckFrequency.resolve(updateCheckInterval: interval)
                }
                set {
                    guard updateEligibility.canUseInAppUpdates else { return }
                    updaterController?.updater.updateCheckInterval = newValue.interval
                }
            }

            var isUpdateChannelEnabled: Bool {
                updateEligibility.canUseInAppUpdates
            }

            var updateUnavailableStatus: String {
                updateEligibility.userFacingStatus
            }

            nonisolated static func sparkleUpdateEligibility(
                bundleIdentifier: String?,
                bundlePath: String = Bundle.main.bundlePath,
                homeDirectory: String = NSHomeDirectory()
            ) -> SaneUpdateEligibility {
                SaneUpdateEligibility.resolve(
                    bundleIdentifier: bundleIdentifier,
                    releaseBundleIdentifier: releaseBundleIdentifier,
                    bundlePath: bundlePath,
                    homeDirectory: homeDirectory
                )
            }

            private func normalizeUpdateCheckFrequency() {
                guard let updater = updaterController?.updater else { return }
                updater.updateCheckInterval = SaneSparkleCheckFrequency.normalizedInterval(from: updater.updateCheckInterval)
            }
        }
    #endif

    // MARK: - App Delegate

    @MainActor
    class SaneSalesAppDelegate: NSObject, NSApplicationDelegate {
        weak var salesManager: SalesManager?

        func applicationDidFinishLaunching(_: Notification) {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            allowQuitWhileSheetIsOpen()
            #if !DEBUG && !APP_STORE
                if SaneAppMover.moveToApplicationsFolderIfNeeded(prompt: .init(
                    messageText: "Move to Applications?",
                    informativeText: "{appName} works best from your Applications folder. Move it there now? You may be asked for your password.",
                    moveButtonTitle: "Move to Applications",
                    cancelButtonTitle: "Not Now"
                )) { return }
            #endif
        }

        /// macOS refuses Quit while a sheet is open, so Cmd-Q did nothing on the welcome screen.
        private func allowQuitWhileSheetIsOpen() {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidUpdate(_:)),
                name: NSWindow.didUpdateNotification,
                object: nil
            )
        }

        // Clearing this once as the sheet opens is not enough: macOS switches it back on
        // a couple of seconds later for a question such as "Disconnect?".
        @objc private func windowDidUpdate(_ notification: Notification) {
            guard let window = notification.object as? NSWindow,
                  window.isSheet, window.preventsApplicationTerminationWhenModal else { return }
            window.preventsApplicationTerminationWhenModal = false
        }

        func applicationDockMenu(_: NSApplication) -> NSMenu? {
            SaneSalesContextMenu.make(
                target: self,
                actions: .init(
                    open: #selector(dockShowWindow),
                    refresh: #selector(dockRefresh),
                    settings: #selector(dockOpenSettings),
                    license: #selector(dockOpenLicense),
                    checkForUpdates: directUpdateAction,
                    rateApp: #selector(dockRateApp),
                    about: #selector(dockOpenAbout),
                    quit: #selector(dockQuit)
                ),
                configureCheckForUpdates: directUpdateConfigurator
            )
        }

        @objc private func dockShowWindow() {
            WindowActionStorage.shared.showMainWindow()
        }

        @objc private func dockRefresh() {
            guard let manager = salesManager else { return }
            Task {
                await manager.refresh()
            }
        }

        #if !APP_STORE
            private var directUpdateAction: Selector? {
                #selector(dockCheckForUpdates)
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

            @objc private func dockCheckForUpdates() {
                UpdateService.shared.checkForUpdates()
            }
        #else
            private var directUpdateAction: Selector? {
                nil
            }

            private var directUpdateConfigurator: ((NSMenuItem) -> Void)? {
                nil
            }
        #endif

        @objc private func dockOpenSettings() {
            SettingsTabNavigationStorage.shared.requestShowSettingsTab()
        }

        @objc private func dockOpenLicense() {
            SettingsTabNavigationStorage.shared.requestShowSettingsTab(.licenseOrGeneral)
        }

        @objc private func dockOpenAbout() {
            SettingsTabNavigationStorage.shared.requestShowSettingsTab(.about)
        }

        @objc private func dockRateApp() {
            NSWorkspace.shared.open(ReviewPromptManager.appStoreReviewURL)
        }

        @objc private func dockQuit() {
            NSApp.terminate(nil)
        }
    }

    // MARK: - App

    @main
    struct SaneSalesMacApp: App {
        @NSApplicationDelegateAdaptor(SaneSalesAppDelegate.self) private var appDelegate
        @State private var manager = SalesManager()
        @State private var reviewPromptManager = ReviewPromptManager()
        @State private var storeKitManager = StoreKitManager()
        @State private var menuBarManager: MenuBarManager?
        #if APP_STORE
            @State private var licenseService = LicenseService(
                appName: "SaneSales",
                purchaseBackend: .appStore(productID: StoreKitManager.legacyProProductID),
                keychain: KeychainService.testLicenseKeys,
                userDefaults: SalesStorage.preferences
            )
        #else
            @State private var licenseService = LicenseService(
                appName: "SaneSales",
                checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanesales"),
                keychain: KeychainService.testLicenseKeys,
                directCopy: LicenseService.DirectCopy.saneSales,
                proTrial: .init(storageKeyPrefix: "sanesales.pro_trial"),
                userDefaults: SalesStorage.preferences
            )
        #endif

        @AppStorage("showInMenuBar", store: SalesStorage.preferences) private var showInMenuBar = true
        @AppStorage("showInDock", store: SalesStorage.preferences) private var showInDock = SaneBackgroundAppDefaults.showDockIcon
        @Environment(\.scenePhase) private var scenePhase
        @AppStorage("showRevenueInMenuBar", store: SalesStorage.preferences) private var showRevenueInMenuBar = false
        @AppStorage("hasSeenWelcome", store: SalesStorage.preferences) private var hasSeenWelcome = false
        @AppStorage("demo_mode", store: SalesStorage.preferences) private var demoModeEnabled = false

        private let automaticRefreshInterval: TimeInterval = 12 * 60 * 60

        init() {
            #if !APP_STORE
                // Direct distribution: all features unlocked (donate-based model)
                OpenSourceRelease.activate()
                DirectSupport.install()
            #endif
            if CommandLine.arguments.contains("--uitest-reset") {
                SalesManager.resetUITestPersistentState()
            }

            SaneSalesLaunchOverrides.applyPersistentUIState()

            // Defer Dock/accessory policy until NSApp exists.
            let showDock = Self.defaultShowDockPreference()
            SaneActivationPolicy.applyInitialPolicy(showDockIcon: showDock)
        }

        nonisolated static func defaultShowDockPreference(
            userDefaults: UserDefaults = SalesStorage.preferences
        ) -> Bool {
            userDefaults.object(forKey: "showInDock") as? Bool ?? SaneBackgroundAppDefaults.showDockIcon
        }

        private var forcedProModeEnabled: Bool {
            let environment = ProcessInfo.processInfo.environment
            return environment["SANEAPPS_FORCE_PRO_MODE"] == "1" || CommandLine.arguments.contains("--force-pro-mode")
        }

        var body: some Scene {
            WindowGroup(id: "main") {
                Group {
                        ContentView()
                            .environment(manager)
                            .environment(storeKitManager)
                            .environment(licenseService)
                            .modifier(WindowActionCapture())
                            .background(MainWindowCaptureView())
                            .preferredColorScheme(.dark)
                            // Narrower than 900 the Settings rows wrapped their buttons onto a second line.
                            .frame(minWidth: 900, minHeight: 520)
                            .onOpenURL { url in
                                handleDeepLink(url)
                            }
                            .onAppear {
                                appDelegate.salesManager = manager
                                licenseService.checkCachedLicense()

                                // Sync license and demo state into manager for Pro gating
                                syncProAccess()

                                setupMenuBar()
                            }
                            .task {
                                // Initialize StoreKit 2 for App Store builds
                                #if APP_STORE
                                    await storeKitManager.start()
                                #endif
                                if CommandLine.arguments.contains("--demo") || demoModeEnabled ||
                                    SalesStorage.preferences.bool(forKey: "loadDemoData") {
                                    DemoData.loadInto(
                                        manager: manager,
                                        connectedProviders: manager.demoConnectedProviders()
                                    )
                                    syncProAccess()
                                }
                                await runAutomaticRefreshLoop()
                            }
                            .sheet(isPresented: Binding(
                                get: { !hasSeenWelcome },
                                set: { isShowing in
                                    if !isShowing {
                                        hasSeenWelcome = true
                                        if showInMenuBar, menuBarManager == nil {
                                            menuBarManager = MenuBarManager(
                                                salesManager: manager,
                                                showRevenue: effectiveShowRevenueInMenuBar
                                            )
                                        }
                                    }
                                }
                            )) {
                                WelcomeGateView(
                                    appName: "SaneSales",
                                    appIcon: "dollarsign.circle.fill",
                                    freeFeatures: [
                                        (icon: "play.circle", text: "Demo mode to explore"),
                                        (icon: "chart.bar", text: "Sample orders, products, and revenue"),
                                        (icon: "link", text: "Connect Lemon Squeezy, Gumroad, and Stripe"),
                                        (icon: "shield", text: "Private local demo data")
                                    ],
                                    proFeatures: Self.onboardingProFeatures,
                                    licenseService: licenseService,
                                    donationURL: Self.onboardingDonationURL,
                                    // Every feature unlocks at launch, so "just bought" must not close the welcome.
                                    autoDismissOnPro: false,
                                    secondaryCompletionActionLabel: "Try Demo Data",
                                    secondaryCompletionAccessibilityIdentifier: "onboarding.demoButton",
                                    onSecondaryCompletion: {
                                        manager.enableDemoMode()
                                    }
                                )
                            }
                }
            }
            .defaultAppStorage(SalesStorage.preferences)
            .defaultSize(width: 1000, height: 680)
            .onChange(of: showInMenuBar) { _, newValue in
                handleMenuBarToggle(newValue)
            }
            .onChange(of: showInDock) { _, newValue in
                SaneActivationPolicy.applyPolicy(showDockIcon: newValue)
            }
            .onChange(of: showRevenueInMenuBar) { _, newValue in
                menuBarManager?.setShowRevenue(manager.hasLiveProviderAccess && newValue)
            }
            .onChange(of: demoModeEnabled) { _, _ in
                syncProAccess()
            }
            .onChange(of: manager.isAnyConnected) { _, _ in
                syncProAccess()
            }
            .onChange(of: manager.metrics) { _, _ in
                menuBarManager?.updateTitle()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    syncProAccess()
                    Task { await refreshLiveDataIfStale() }
                }
            }
            .onChange(of: licenseService.isPro) { _, _ in
                syncProAccess()
                if showInMenuBar, menuBarManager == nil {
                    menuBarManager = MenuBarManager(salesManager: manager, showRevenue: effectiveShowRevenueInMenuBar)
                }
            }
            .onChange(of: licenseService.hasCompletedPurchaseStateRefresh) { _, _ in
                syncProAccess()
            }
            #if APP_STORE
            .onChange(of: manager.lastUpdated) { previous, updated in
                guard let updated, updated != previous, scenePhase == .active,
                      manager.hasLiveProviderAccess, !manager.isDemoModeActive,
                      !SalesStorage.isIsolated, manager.error == nil,
                      abs(updated.timeIntervalSinceNow) < 5 else { return }
                reviewPromptManager.recordPositiveEvent()
                reviewPromptManager.requestReviewIfAppropriate()
            }
            .onChange(of: storeKitManager.hasRefreshed) { _, _ in syncProAccess() }
            #endif
            .onChange(of: storeKitManager.isPro) { _, _ in
                syncProAccess()
                if showInMenuBar, menuBarManager == nil {
                    menuBarManager = MenuBarManager(salesManager: manager, showRevenue: effectiveShowRevenueInMenuBar)
                }
            }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button(SaneStandardMenu.settingsTitle) {
                        showSettingsTab()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
                #if !APP_STORE
                    CommandGroup(after: .appInfo) {
                        Button(SaneStandardMenu.checkForUpdatesTitle) {
                            UpdateService.shared.checkForUpdates()
                        }
                        .disabled(!UpdateService.shared.isUpdateChannelEnabled)
                        .help(UpdateService.shared.isUpdateChannelEnabled ? "" : UpdateService.shared.updateUnavailableStatus)
                    }
                #endif
            }
        }

        private static var onboardingDonationURL: URL? {
            #if APP_STORE
                return nil
            #else
                return OpenSourceRelease.donationURL
            #endif
        }

        private static var onboardingProFeatures: [(icon: String, text: String)] {
            #if APP_STORE
                return [
                    (icon: "checkmark", text: "Every live tracking tool is included:"),
                    (icon: "shield", text: "iCloud Keychain provider sync"),
                    (icon: "chart.line.uptrend.xyaxis", text: "7-day, 30-day, custom date ranges, and all-time trends"),
                    (icon: "list.bullet.rectangle", text: "Full order history"),
                    (icon: "tablecells", text: "CSV export"),
                    (icon: "chart.pie", text: "Deeper product comparisons"),
                    (icon: "menubar.rectangle", text: "Menu bar quick glance"),
                    (icon: "widget.small", text: "Desktop widgets")
                ]
            #else
                return [
                    (icon: "checkmark", text: "Every feature is included"),
                    (icon: "shield", text: "iCloud Keychain provider sync"),
                    (icon: "chart.line.uptrend.xyaxis", text: "7-day, 30-day, custom date ranges, and all-time trends"),
                    (icon: "list.bullet.rectangle", text: "Full order history"),
                    (icon: "tablecells", text: "CSV export"),
                    (icon: "chart.pie", text: "Deeper product comparisons"),
                    (icon: "menubar.rectangle", text: "Menu bar quick glance"),
                    (icon: "widget.small", text: "Desktop widgets")
                ]
            #endif
        }

        private func syncProAccess() {
            storeKitManager.updateLicense(isPro: licenseService.isPro)
            #if APP_STORE
                // App Store build: use StoreKit 2 for entitlement
                let isPaidOrForced = storeKitManager.isPro || forcedProModeEnabled
                manager.updateProAccess(
                    isPaidPro: storeKitManager.isPro,
                    forcePro: forcedProModeEnabled,
                    demoModeEnabled: demoModeEnabled || CommandLine.arguments.contains("--demo")
                )
            #else
                // Direct distribution: all features unlocked
                let isPaidOrForced = true
                manager.updateProAccess(
                    isPaidPro: true,
                    forcePro: true,
                    demoModeEnabled: demoModeEnabled || CommandLine.arguments.contains("--demo")
                )
            #endif
            if licenseService.hasCompletedPurchaseStateRefresh && storeKitManager.hasRefreshed {
                manager.resetUnpaidLiveAccessToDemoIfNeeded(isPaidOrForced: isPaidOrForced)
            }
            menuBarManager?.setShowRevenue(effectiveShowRevenueInMenuBar)
        }

        private var isWaitingForAppStorePurchaseState: Bool {
            licenseService.usesAppStorePurchase && !licenseService.hasCompletedPurchaseStateRefresh
        }

        private func refreshLiveDataIfStale(force: Bool = false) async {
            syncProAccess()
            guard manager.isAnyConnected, !manager.isLoading else { return }
            guard !isWaitingForAppStorePurchaseState || manager.hasLiveProviderAccess else { return }
            if force || manager.lastUpdated == nil || Date().timeIntervalSince(manager.lastUpdated!) >= automaticRefreshInterval {
                await manager.refresh()
            }
        }

        private func runAutomaticRefreshLoop() async {
            await refreshLiveDataIfStale()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(automaticRefreshInterval * 1_000_000_000))
                if Task.isCancelled { return }
                await refreshLiveDataIfStale(force: true)
            }
        }

        private func setupMenuBar() {
            guard showInMenuBar, menuBarManager == nil else { return }
            menuBarManager = MenuBarManager(salesManager: manager, showRevenue: effectiveShowRevenueInMenuBar)
        }

        private func showSettingsTab() {
            SettingsTabNavigationStorage.shared.requestShowSettingsTab()
        }

        private func handleDeepLink(_ url: URL) {
            guard url.scheme == "sanesales" else { return }
            if url.host == "license" || url.path == "/license" {
                SettingsTabNavigationStorage.shared.requestShowSettingsTab(.licenseOrGeneral)
            } else {
                SettingsTabNavigationStorage.shared.requestShowSettingsTab()
            }
        }

        private func handleMenuBarToggle(_ show: Bool) {
            if show {
                menuBarManager = MenuBarManager(salesManager: manager, showRevenue: effectiveShowRevenueInMenuBar)
            } else {
                menuBarManager?.tearDown()
                menuBarManager = nil
            }
        }

        private var effectiveShowRevenueInMenuBar: Bool {
            manager.hasLiveProviderAccess && showRevenueInMenuBar
        }
    }

    struct WindowActionCapture: ViewModifier {
        @Environment(\.openWindow) private var openWindow

        func body(content: Content) -> some View {
            content
                .onAppear {
                    WindowActionStorage.shared.capture(openWindow)
                }
        }
    }

    struct MainWindowCaptureView: NSViewRepresentable {
        func makeNSView(context _: Context) -> NSView {
            let view = NSView()
            DispatchQueue.main.async {
                WindowActionStorage.shared.captureMainWindow(view.window)
            }
            return view
        }

        func updateNSView(_ nsView: NSView, context _: Context) {
            DispatchQueue.main.async {
                WindowActionStorage.shared.captureMainWindow(nsView.window)
            }
        }
    }

    // Reuse ContentView from iOS/ (shared code)
#endif
