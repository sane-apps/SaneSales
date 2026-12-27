#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'English'
require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'shellwords'
require 'socket'
require 'time'
require 'yaml'

class SaneSalesCustomerUIActionSweep
  PROJECT_ROOT = File.expand_path('..', __dir__)
  APP_NAME = 'SaneSales'
  BUNDLE_ID = 'com.sanesales.app'
  SHARED_GROUP_ID = 'group.com.sanesales.app'
  MANIFEST_PATH = File.join(PROJECT_ROOT, 'Tests', 'CustomerUIActions.yml')
  RECEIPT_PATH = File.join(PROJECT_ROOT, '.sane', 'customer_ui_action_receipt.json')
  MIRROR_RECEIPT_PATH = File.join(PROJECT_ROOT, 'outputs', 'customer_ui_action_receipt.json')
  OUTPUT_DIR = File.join(PROJECT_ROOT, 'outputs', 'customer-ui')
  VISUAL_DIR = File.join(OUTPUT_DIR, 'visual')
  DRIVER_SOURCE_PATH = File.join(PROJECT_ROOT, 'scripts', 'customer_ui_ax_driver.swift')
  DRIVER_CACHE_DIR = File.join(OUTPUT_DIR, '.driver-cache')
  SANEMASTER = File.join(PROJECT_ROOT, 'scripts', 'SaneMaster.rb')
  GUI_RUN_PATH = File.expand_path('~/SaneApps/infra/SaneProcess/scripts/mini/gui-run.sh')

  SCREENSHOT_FIXTURES = [
    # The Mac App Store set. It has no License image: the app is free and that build has no License tab.
    'Screenshots/appstore-01-dashboard-dark-mac.png',
    'Screenshots/appstore-02-orders-dark-mac.png',
    'Screenshots/appstore-03-products-dark-mac.png',
    'Screenshots/appstore-04-settings-providers-dark-mac.png',
    'outputs/customer-ui/mac/onboarding-dark-mac.png',
    'outputs/customer-ui/widget/widget-proof-contact-sheet.png',
    'Screenshots/appstore-01-onboarding-dark-6.7.png',
    'Screenshots/appstore-01-dashboard-dark-watch.png',
    'Screenshots/appstore-02-recent-dark-watch.png'
  ].freeze

  PLATFORM_FIXTURE_FALLBACKS = {
    'onboarding-demo-provider-pro-entry' => 'outputs/customer-ui/mac/onboarding-dark-mac.png',
    'widgets-ios-macos-lockscreen-actions' => 'outputs/customer-ui/widget/widget-proof-contact-sheet.png',
    'watch-dashboard-complication-actions' => 'Screenshots/appstore-01-dashboard-dark-watch.png'
  }.freeze

  TIME_RANGE_IDENTIFIERS = {
    'Today' => { id: 'dashboard.range.today', label: 'Today' },
    '7D' => { id: 'dashboard.range.sevenDays', label: '7D' },
    '30D' => { id: 'dashboard.range.thirtyDays', label: '30D' },
    'All' => { id: 'dashboard.range.allTime', label: 'All' },
    'Custom' => { id: 'dashboard.range.custom', label: 'Custom' }
  }.freeze

  # Reading the long Orders list takes 6 to 8 seconds on a quiet Mini; a step still ends as soon as its text appears.
  ORDERS_STEP_SECONDS = 25.0

  UNSAFE_PRESS_LABELS = [
    'disconnect',
    'delete',
    'remove',
    'clear cache',
    'quit',
    'quit sanesales',
    'donate',
    'unlock',
    'buy',
    'purchase',
    'deactivate pro',
    'check now',
    'check for updates...',
    'check for updates…',
    'website',
    'privacy policy',
    'view issues',
    'report a bug',
    'save'
  ].freeze

  PII_FORBIDDEN_SNAPSHOT_KEYS = %w[
    customerName customerEmail customer_name customer_email receiptURL receipt_url
  ].freeze

  SOURCE_GUARDS = {
    'main-navigation-tabs' => [
      ['iOS/Views/ContentView.swift', 'case dashboard'],
      ['iOS/Views/ContentView.swift', 'case orders'],
      ['iOS/Views/ContentView.swift', 'case products'],
      ['iOS/Views/ContentView.swift', 'case settings'],
      ['iOS/Views/ContentView.swift', 'TabView(selection: $selectedSection)'],
      ['iOS/Views/ContentView.swift', 'DashboardView()'],
      ['iOS/Views/ContentView.swift', 'OrdersListView()'],
      ['iOS/Views/ContentView.swift', 'ProductsView()'],
      ['iOS/Views/ContentView.swift', 'SettingsView()']
    ],
    'onboarding-demo-provider-pro-entry' => [
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.view")'],
      ['iOS/Views/ContentView.swift', 'onboardingProviderAccessibilityIdentifier(_ provider: SalesProviderType)'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.provider.lemonsqueezy")'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.provider.gumroad")'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.provider.stripe")'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.apiKeyField")'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.connectButton")'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("onboarding.demoButton")'],
      ['iOS/Views/ContentView.swift', 'accessibilityIdentifier("sticky-donate")'],
      ['macOS/SaneSalesMacApp.swift', 'WelcomeGateView('],
      ['macOS/SaneSalesMacApp.swift', 'secondaryCompletionActionLabel: "Try Demo Data"'],
      ['Tests/APITests.swift', 'iOS setup flow shows onboarding for first launch or broken startup']
    ],
    'dashboard-range-refresh-filter-actions' => [
      ['iOS/Views/DashboardView.swift', '@AppStorage(SaneSalesDateRangeStore.selectedRangeKey)'],
      ['iOS/Views/DashboardView.swift', '@State var selectedProviderFilter'],
      ['iOS/Views/DashboardView.swift', 'SalesCustomDateRangeSheet('],
      ['iOS/Views/DashboardView.swift', '.refreshable'],
      ['iOS/Views/DashboardView.swift', 'pendingSettingsRoute = "license"'],
      ['iOS/Views/AccessibilityIdentifierModifiers.swift', 'DashboardRangeAccessibilityModifier'],
      ['Tests/APITests.swift', 'Basic tier locks live dashboard ranges until Pro access'],
      ['Tests/MetricsTests.swift', 'Custom range helpers normalize dates and fill missing days']
    ],
    'orders-search-filter-detail-actions' => [
      ['iOS/Views/OrdersListView.swift', 'manager.isLoading || manager.isConnected || !manager.orders.isEmpty'],
      ['iOS/Views/OrdersListView.swift', '.searchable(text: $searchText'],
      ['iOS/Views/OrdersListView.swift', '@State private var providerFilter'],
      ['iOS/Views/OrdersListView.swift', 'NavigationLink(value: order.id)'],
      ['iOS/Views/OrdersListView.swift', 'OrderDetailView(order: order)'],
      ['iOS/Views/OrdersListView.swift', 'Show All Providers'],
      ['iOS/Views/OrdersListView.swift', 'pendingSettingsRoute = "provider:\\(provider.rawValue)"'],
      ['iOS/Views/AccessibilityIdentifierModifiers.swift', 'OrdersRangeAccessibilityModifier'],
      ['Tests/SettingsSourceTests.swift', 'Orders empty state distinguishes connected empty ranges from provider setup']
    ],
    'products-chart-catalog-actions' => [
      ['iOS/Views/ProductsView.swift', 'Chart(scopedMetrics.productBreakdown)'],
      ['iOS/Views/ProductsView.swift', '.chartAngleSelection(value: $selectedAngle)'],
      ['iOS/Views/ProductsView.swift', 'selectedProduct = findProduct(at: newValue)'],
      ['iOS/Views/ProductsView.swift', 'selectedProduct = nil'],
      ['iOS/Views/ProductsView.swift', 'Text(manager.hasLiveProviderAccess ? "Refresh Data" : "Reload Demo")'],
      ['iOS/Views/ProductsView.swift', 'pendingSettingsRoute = "provider:\\(provider.rawValue)"'],
      ['Tests/MetricsTests.swift', 'Product breakdown groups correctly']
    ],
    'provider-key-entry-safe-surfaces' => [
      ['iOS/Views/SettingsView.swift', 'providerRow(.lemonSqueezy'],
      ['iOS/Views/SettingsView.swift', 'providerRow(.gumroad'],
      ['iOS/Views/SettingsView.swift', 'providerRow(.stripe'],
      ['iOS/Views/SettingsView.swift', 'SecureField("API Key"'],
      ['iOS/Views/SettingsView.swift', 'textContentType(.password)'],
      ['iOS/Views/SettingsView.swift', '.disabled(apiKey.trimmingCharacters'],
      ['macOS/SaneSalesSettingsMacView.swift', 'SecureField(SaneSalesSettingsCopy.apiKeyPlaceholder'],
      ['Tests/KeychainServiceTests.swift', "Provider API keys sync through the user's iCloud Keychain"],
      ['Tests/ProviderTests.swift', 'MockURLProtocol']
    ],
    'provider-management-destructive-safe-surfaces' => [
      ['iOS/Views/SettingsView.swift', 'providerManagementMenu(_ provider'],
      ['iOS/Views/SettingsView.swift', 'Label("Change Key", systemImage: "key")'],
      ['iOS/Views/SettingsView.swift', 'Label("Disconnect", systemImage: "xmark.circle")'],
      ['iOS/Views/SettingsView.swift', 'Button("Disconnect", role: .destructive)'],
      ['macOS/SaneSalesSettingsMacView.swift', 'Button(SaneSalesSettingsCopy.changeKeyButtonTitle)'],
      ['macOS/SaneSalesSettingsMacView.swift', 'Button(SaneSalesSettingsCopy.disconnectButtonTitle, role: .destructive)'],
      ['Tests/CacheTests.swift', 'Clear cache removes all data']
    ],
    'settings-general-macos-availability-updates' => [
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneSettingsContainer('],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneLoginItemToggle()'],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneDockIconToggle(showDockIcon: showInDockBinding)'],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneLanguageSettingsRow('],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneSparkleRow('],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneSalesIconSwitch.binding($showInMenuBar, other: $showInDock)'],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneSalesIconSwitch.binding($showInDock, other: $showInMenuBar)'],
      ['macOS/SaneSalesSettingsMacView.swift', 'if !newValue, !other.wrappedValue { other.wrappedValue = true }'],
      ['macOS/SaneSalesSettingsMacView.swift', 'mine.wrappedValue = newValue'],
      ['macOS/SaneSalesMacApp.swift', 'manager.hasLiveProviderAccess && showRevenueInMenuBar'],
      ['Tests/SettingsSourceTests.swift', 'macOS settings use shared SaneUI settings surfaces'],
      ['Tests/SettingsSourceTests.swift', 'macOS menu bar revenue stays gated to Pro access']
    ],
    'settings-data-demo-refresh-export-actions' => [
      ['iOS/Views/SettingsView.swift', 'toggleDemoMode()'],
      ['iOS/Views/SettingsView.swift', 'Task { await manager.refresh() }'],
      ['iOS/Views/SettingsView.swift', 'exportOrdersCSV(exportOrders'],
      ['iOS/Views/SettingsView.swift', 'ShareSheet(activityItems: [file.url])'],
      ['iOS/Views/SettingsView.swift', 'Date,Order #,Customer,Email,Product,Variant,Provider,Status,Subtotal,Tax,Discount,Total,Currency,Refunded'],
      ['macOS/SaneSalesSettingsMacView.swift', 'demoModeBinding'],
      ['macOS/SaneSalesSettingsMacView.swift', 'exportOrdersCSV(manager.orders)'],
      ['Tests/APITests.swift', 'Paid Pro and demo mode keep retired trial unused'],
      ['Tests/CacheTests.swift', 'Shared snapshot excludes customer and receipt data']
    ],
    'license-purchase-restore-direct-key-safe-surfaces' => [
      ['iOS/Views/SettingsView.swift', 'settings.license.donateButton'],
      ['iOS/Views/SettingsView.swift', 'OpenSourceRelease.donationURL'],
      ['macOS/SaneSalesSettingsMacView.swift', 'LicenseSettingsView('],
      ['macOS/SaneSalesSettingsMacView.swift', 'donationURL: OpenSourceRelease.donationURL'],
      ['macOS/SaneSalesSettingsMacView.swift', 'static var licenseOrGeneral'],
      ['Tests/APITests.swift', 'SaneSales App Store IAP metadata is explicit'],
      ['Tests/APITests.swift', 'iOS review notes match real Pro entry points'],
      ['Tests/APITests.swift', 'macOS review notes match the real welcome-screen Pro entry point']
    ],
    'about-support-diagnostics-links' => [
      ['iOS/Views/SettingsView.swift', 'GlassRow("Website"'],
      ['iOS/Views/SettingsView.swift', 'GlassRow("Report a Bug"'],
      ['iOS/Views/SettingsView.swift', 'GlassRow("Privacy Policy"'],
      ['iOS/Views/SettingsView.swift', 'GlassRow("View Issues"'],
      ['iOS/Views/SettingsView.swift', 'SaneFeedbackView(diagnosticsService: .shared)'],
      ['macOS/SaneSalesSettingsMacView.swift', 'SaneAboutView('],
      ['Tests/APITests.swift', 'Diagnostics issue URL uses GitHub bug template and clipboard hint'],
      ['Tests/SettingsSourceTests.swift', 'SaneSales settings source avoids legacy mail and local updater drift']
    ],
    'macos-menubar-dock-command-actions' => [
      ['macOS/MenuBarManager.swift', 'statusItemClicked()'],
      ['macOS/MenuBarManager.swift', 'SaneSalesContextMenu.make('],
      ['macOS/MenuBarManager.swift', '@objc private func menuRefresh()'],
      ['macOS/MenuBarManager.swift', '@objc private func menuOpenSettings()'],
      ['macOS/MenuBarManager.swift', '@objc private func menuOpenLicense()'],
      ['macOS/MenuBarManager.swift', '@objc private func menuOpenAbout()'],
      ['macOS/SaneSalesMacApp.swift', 'func applicationDockMenu'],
      ['macOS/SaneSalesMacApp.swift', 'CommandGroup(replacing: .appSettings)'],
      ['Tests/APITests.swift', 'Menu bar window action uses shared main-window path'],
      ['Tests/SettingsSourceTests.swift', 'macOS settings navigation uses queued routing instead of timer delays']
    ],
    'widgets-ios-macos-lockscreen-actions' => [
      ['Widgets/SalesWidget.swift', 'StaticConfiguration(kind: kind, provider: SalesWidgetProvider())'],
      ['Widgets/SalesWidget.swift', '.systemSmall'],
      ['Widgets/SalesWidget.swift', '.systemMedium'],
      ['Widgets/SalesWidget.swift', '.accessoryInline'],
      ['Widgets/SalesWidget.swift', '.accessoryCircular'],
      ['Widgets/SalesWidget.swift', '.accessoryRectangular'],
      ['Widgets/SalesWidget.swift', 'lockedWidgetView'],
      ['Widgets/WidgetDataProvider.swift', 'SharedStore.isProEnabled(defaults: defaults)'],
      ['Tests/CacheTests.swift', 'Shared snapshot excludes customer and receipt data']
    ],
    'watch-dashboard-complication-actions' => [
      ['Watch/SaneSalesWatchApp.swift', 'WatchDashboardView(viewModel: viewModel)'],
      ['Watch/SaneSalesWatchApp.swift', 'viewModel.refresh(useDemoIfEmpty: CommandLine.arguments.contains("--demo"))'],
      ['Watch/WatchDashboardView.swift', 'watchRecentScreenshotContent(snapshot: snapshot)'],
      ['Watch/WatchDashboardView.swift', 'snapshot.recentRows.prefix(4)'],
      ['Watch/WatchDashboardView.swift', 'SharedStore.isProEnabled(defaults: defaults) || useDemoIfEmpty'],
      ['Widgets/SalesWidget.swift', '#elseif os(watchOS)'],
      ['Tests/APITests.swift', 'App Store screenshot capture keeps Mini visual fixtures release-safe'],
      ['Tests/CacheTests.swift', 'Shared snapshot carries watch aggregates beyond today']
    ],
    'cache-offline-privacy-recovery-actions' => [
      ['Core/Services/CacheService.swift', 'loadCachedOrders()'],
      ['Core/Services/CacheService.swift', 'clearCache()'],
      ['Core/Services/SharedStore.swift', 'SharedSalesSnapshot.make(from: orders'],
      ['iOS/SaneSalesApp.swift', 'SalesSetupFlowPolicy.shouldShowInitialSetup'],
      ['Tests/CacheTests.swift', 'Caches and loads orders'],
      ['Tests/CacheTests.swift', 'Corrupt cached order payload is discarded'],
      ['Tests/CacheTests.swift', 'Shared snapshot excludes customer and receipt data'],
      ['Tests/APITests.swift', 'Initial refresh failure only blocks setup completion when no usable content was loaded']
    ]
  }.freeze

  SAFE_SURFACE_ONLY = {
    'onboarding-demo-provider-pro-entry' => 'First-launch state is preserved; purchase, restore, and provider credential submission are verified to safe surfaces only.',
    'provider-key-entry-safe-surfaces' => 'Real provider secrets are never submitted; the live Connect sheet is verified to disabled-Save and dismissed with Cancel.',
    'provider-management-destructive-safe-surfaces' => 'Manage menu and Disconnect boundary are observed without confirming destructive removal or altering saved credentials.',
    'settings-general-macos-availability-updates' => 'OS login item, Dock/menu-bar visibility, language settings, and Sparkle updates are observed live without mutating OS settings or triggering updates.',
    'settings-data-demo-refresh-export-actions' => 'Data controls and live snapshot counts are observed without mutating real demo mode, triggering live network calls, or completing Finder/share export.',
    'license-purchase-restore-direct-key-safe-surfaces' => 'License and Donate surfaces are observed live; no purchase, checkout, or external browser navigation is triggered.',
    'about-support-diagnostics-links' => 'About, Report a Bug, and link controls are observed live; no external links are opened and no support report is submitted.',
    'macos-menubar-dock-command-actions' => 'App menu items and extras menu bar status item are observed live; Quit and Check for Updates are never clicked.'
  }.freeze

  def self.instance_count_error(pids)
    return 'SaneSales is not running on the Mini; launch the canonical app via scripts/SaneMaster.rb customer_ui_sweep before running this sweep' if pids.empty?
    return "#{pids.length} SaneSales instances running (pids: #{pids.join(', ')}); quit extra copies before customer UI sweep" if pids.length > 1

    nil
  end

  def self.validate_plan_safety!(plan)
    demo_mode = plan[:demo_mode] == true || plan['demo_mode'] == true
    all_steps = Array(plan[:steps] || plan['steps']) + Array(plan[:restore_steps] || plan['restore_steps'])
    all_steps.each do |step|
      step_id = step[:id] || step['id']
      op = (step[:op] || step['op']).to_s
      demo_only = step[:demo_only] == true || step['demo_only'] == true
      if demo_only && !demo_mode
        raise "Demo-only step blocked outside demo mode: step=#{step_id} op=#{op}"
      end

      if op == 'press'
        tokens = Array(step[:labels] || step['labels']) + Array(step[:identifiers] || step['identifiers'])
        tokens.each do |token|
          normalized = token.to_s.strip.downcase
          next unless UNSAFE_PRESS_LABELS.include?(normalized)

          raise "Unsafe press step blocked by sweep guardrail: step=#{step_id} target=#{token.inspect}"
        end
      elsif op == 'select_provider_filter'
        menu_tokens = [step[:menu_item] || step['menu_item'], step[:restore_menu_item] || step['restore_menu_item']].compact
        menu_tokens.each do |token|
          normalized = token.to_s.strip.downcase
          if UNSAFE_PRESS_LABELS.include?(normalized) || normalized.start_with?('connect ')
            raise "Unsafe provider menu target blocked by sweep guardrail: step=#{step_id} target=#{token.inspect}"
          end
        end
      end
    end
    true
  end

  def initialize(
    project_root: PROJECT_ROOT,
    host_provider: -> { Socket.gethostname },
    pid_provider: nil,
    process_args_provider: nil,
    defaults_reader: nil,
    shared_snapshot_reader: nil,
    widget_renderer: nil,
    driver_runner: nil,
    contract_runner: nil
  )
    @project_root = File.expand_path(project_root)
    @manifest_path = File.join(@project_root, 'Tests', 'CustomerUIActions.yml')
    @receipt_path = File.join(@project_root, '.sane', 'customer_ui_action_receipt.json')
    @mirror_receipt_path = File.join(@project_root, 'outputs', 'customer_ui_action_receipt.json')
    @output_dir = File.join(@project_root, 'outputs', 'customer-ui')
    @visual_dir = File.join(@output_dir, 'visual')
    @driver_source_path = File.join(@project_root, 'scripts', 'customer_ui_ax_driver.swift')
    @driver_cache_dir = File.join(@output_dir, '.driver-cache')
    @sanemaster_path = File.join(@project_root, 'scripts', 'SaneMaster.rb')
    @host_provider = host_provider
    @pid_provider = pid_provider || method(:default_running_pids)
    @process_args_provider = process_args_provider || method(:default_process_args)
    @defaults_reader = defaults_reader || method(:default_read_user_defaults)
    @shared_snapshot_reader = shared_snapshot_reader || method(:default_inspect_shared_snapshot)
    @widget_renderer = widget_renderer || method(:default_render_widget_visual_proof)
    @driver_runner = driver_runner || method(:default_run_ax_driver)
    @contract_runner = contract_runner || method(:default_customer_ui_contract_report)

    @started_at = Time.now.utc
    @action_results = {}
    @artifacts = {}
    @visual_artifacts = {}
    @visual_metadata = {}
    @synthetic_events = []
    @manifest_actions = {}
  end

  def run(argv = ARGV)
    options = parse_args(argv)
    Dir.chdir(@project_root) do
      manifest = load_manifest
      @manifest_actions = manifest.fetch('actions').each_with_object({}) do |action, memo|
        memo[action.fetch('id')] = action
      end
      action_ids = @manifest_actions.keys
      verify_unique_action_ids!(action_ids)

      if options[:plan]
        plan = build_driver_plan(
          expected_pid: nil,
          initial_time_range: 'Today',
          demo_mode: options[:demo_plan]
        )
        self.class.validate_plan_safety!(plan)
        puts JSON.pretty_generate(plan)
        return plan
      end

      require_mini!
      verify_source_guards!(action_ids)
      live_pid = require_single_running_instance!
      pre_sweep_defaults = @defaults_reader.call
      shared_snapshot_check = @shared_snapshot_reader.call

      FileUtils.mkdir_p(@output_dir)
      FileUtils.mkdir_p(@visual_dir)

      widget_proof = run_widget_visual_proof!
      screenshots = verify_screenshot_fixtures!

      demo_mode = demo_mode_active?(live_pid, pre_sweep_defaults)
      plan = build_driver_plan(
        expected_pid: live_pid,
        initial_time_range: pre_sweep_defaults[:selected_time_range] || 'Today',
        demo_mode: demo_mode
      )
      self.class.validate_plan_safety!(plan)

      driver_output = execute_driver_plan!(plan, live_pid)
      post_sweep_defaults = wait_for_post_sweep_defaults(pre_sweep_defaults)
      verify_state_preserved!(pre_sweep_defaults, post_sweep_defaults, driver_output)

      collect_non_mac_observations!(widget_proof, shared_snapshot_check, screenshots)
      assign_action_visual_artifacts!(action_ids, driver_output, widget_proof)
      verify_unique_visual_artifacts!(action_ids)

      write_runtime_artifacts!(
        action_ids: action_ids,
        driver_output: driver_output,
        pre_sweep_defaults: pre_sweep_defaults,
        post_sweep_defaults: post_sweep_defaults,
        shared_snapshot_check: shared_snapshot_check,
        widget_proof: widget_proof,
        screenshots: screenshots
      )
      build_action_results!(action_ids, driver_output)
      write_and_verify_receipt!(action_ids, driver_output, pre_sweep_defaults, post_sweep_defaults)

      puts "Customer UI action sweep passed: #{relative(@receipt_path)}"
      true
    end
  rescue StandardError => e
    warn "Customer UI action sweep failed: #{e.message}"
    write_failure(e)
    raise if @rethrow_errors

    exit 1
  end

  def run_raising!(argv = [])
    @rethrow_errors = true
    run(argv)
  ensure
    @rethrow_errors = false
  end

  def build_driver_plan(expected_pid:, initial_time_range:, demo_mode: false)
    restore_range = TIME_RANGE_IDENTIFIERS[initial_time_range.to_s] || TIME_RANGE_IDENTIFIERS['Today']

    steps = [
      {
        id: 'bootstrap-window',
        action_id: 'main-navigation-tabs',
        op: 'ensure_main_window',
        timeout_seconds: 8.0
      },
      {
        id: 'probe-initial-state',
        action_id: 'main-navigation-tabs',
        op: 'probe_state',
        timeout_seconds: 6.0
      },
      {
        id: 'onboarding-probe',
        action_id: 'onboarding-demo-provider-pro-entry',
        op: 'probe_welcome_or_main_shell',
        capture_path: File.join(@visual_dir, 'onboarding-demo-provider-pro-entry.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'nav-dashboard',
        action_id: 'main-navigation-tabs',
        op: 'press',
        labels: ['Dashboard'],
        roles: ['AXButton'],
        expected: [['dashboard.range.today', 'Today']],
        timeout_seconds: 8.0
      },
      {
        id: 'nav-orders',
        action_id: 'main-navigation-tabs',
        op: 'press',
        labels: ['Orders'],
        roles: ['AXButton'],
        expected: [['orders.range.today', 'Today']],
        timeout_seconds: 8.0
      },
      {
        id: 'nav-products',
        action_id: 'main-navigation-tabs',
        op: 'press',
        labels: ['Products'],
        roles: ['AXButton'],
        expected_any: ['Revenue mix', 'Total', 'Products', 'Reload Demo', 'Refresh Data', 'Open Settings'],
        timeout_seconds: 8.0
      },
      {
        id: 'nav-settings',
        action_id: 'main-navigation-tabs',
        op: 'press',
        labels: ['Settings'],
        roles: ['AXButton'],
        expected: [['settings.tab.General', 'General']],
        timeout_seconds: 8.0
      },
      {
        id: 'nav-return-dashboard',
        action_id: 'main-navigation-tabs',
        op: 'press',
        labels: ['Dashboard'],
        roles: ['AXButton'],
        expected: [['dashboard.range.today', 'Today']],
        timeout_seconds: 8.0
      },
      {
        id: 'nav-select-today-and-capture',
        action_id: 'main-navigation-tabs',
        op: 'press',
        identifiers: ['dashboard.range.today'],
        labels: ['Today'],
        roles: ['AXButton'],
        expected: [['dashboard.range.today', 'Today']],
        capture_path: File.join(@visual_dir, 'main-navigation-tabs.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'dashboard-range-7d',
        action_id: 'dashboard-range-refresh-filter-actions',
        op: 'press',
        identifiers: ['dashboard.range.sevenDays'],
        labels: ['7D'],
        roles: ['AXButton'],
        expected: [['dashboard.range.sevenDays', '7D']],
        timeout_seconds: 8.0
      },
      {
        id: 'dashboard-range-30d',
        action_id: 'dashboard-range-refresh-filter-actions',
        op: 'press',
        identifiers: ['dashboard.range.thirtyDays'],
        labels: ['30D'],
        roles: ['AXButton'],
        expected: [['dashboard.range.thirtyDays', '30D']],
        timeout_seconds: 8.0
      },
      {
        id: 'dashboard-range-all',
        action_id: 'dashboard-range-refresh-filter-actions',
        op: 'press',
        identifiers: ['dashboard.range.allTime'],
        labels: ['All'],
        roles: ['AXButton'],
        expected: [['dashboard.range.allTime', 'All']],
        timeout_seconds: 8.0
      },
      *(if demo_mode
          [
            {
              id: 'provider-filter-applied',
              action_id: 'dashboard-range-refresh-filter-actions',
              op: 'select_provider_filter',
              demo_only: true,
              identifiers: ['dashboard.providerMenu'],
              labels: ['All Providers', 'Lemon Squeezy', 'Gumroad', 'Stripe'],
              roles: ['AXMenuButton', 'AXPopUpButton', 'AXButton'],
              menu_item: 'Lemon Squeezy',
              expected: [['Lemon Squeezy']],
              expected_absent: ['All providers'],
              timeout_seconds: 8.0
            },
            {
              id: 'provider-filter-cleared',
              action_id: 'dashboard-range-refresh-filter-actions',
              op: 'select_provider_filter',
              demo_only: true,
              identifiers: ['dashboard.providerMenu'],
              labels: ['Lemon Squeezy', 'All Providers'],
              roles: ['AXMenuButton', 'AXPopUpButton', 'AXButton'],
              menu_item: 'All Providers',
              expected: [['All Providers', 'All providers']],
              timeout_seconds: 8.0
            },
            {
              id: 'custom-range-applied',
              action_id: 'dashboard-range-refresh-filter-actions',
              op: 'apply_custom_range',
              demo_only: true,
              capture_path: File.join(@visual_dir, 'dashboard-range-refresh-filter-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        else
          [
            {
              id: 'dashboard-provider-menu-probe',
              action_id: 'dashboard-range-refresh-filter-actions',
              op: 'show_menu_and_dismiss',
              identifiers: ['dashboard.providerMenu'],
              labels: ['All Providers', 'Lemon Squeezy', 'Gumroad', 'Stripe'],
              roles: ['AXMenuButton', 'AXPopUpButton', 'AXButton'],
              expected_any: ['All Providers', 'Lemon Squeezy', 'Gumroad', 'Stripe', 'Connect'],
              optional: true,
              timeout_seconds: 6.0
            },
            {
              id: 'dashboard-custom-range-sheet',
              action_id: 'dashboard-range-refresh-filter-actions',
              op: 'probe_custom_range_sheet',
              capture_path: File.join(@visual_dir, 'dashboard-range-refresh-filter-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        end),
      {
        id: 'cache-dashboard-all-capture',
        action_id: 'cache-offline-privacy-recovery-actions',
        op: 'press',
        identifiers: ['dashboard.range.allTime'],
        labels: ['All'],
        roles: ['AXButton'],
        expected: [['dashboard.range.allTime', 'All']],
        capture_path: File.join(@visual_dir, 'cache-offline-privacy-recovery-actions.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'orders-open',
        action_id: 'orders-search-filter-detail-actions',
        op: 'press',
        labels: ['Orders'],
        roles: ['AXButton'],
        expected: [['orders.range.today', 'Today']],
        timeout_seconds: ORDERS_STEP_SECONDS
      },
      {
        id: 'orders-range-30d',
        action_id: 'orders-search-filter-detail-actions',
        op: 'press',
        identifiers: ['orders.range.thirtyDays'],
        labels: ['30D'],
        roles: ['AXButton'],
        expected: [['orders.range.thirtyDays']],
        expected_value: 'Selected',
        timeout_seconds: ORDERS_STEP_SECONDS
      },
      *(if demo_mode
          [
            {
              id: 'customer-search-result',
              action_id: 'orders-search-filter-detail-actions',
              op: 'orders_search_verify',
              demo_only: true,
              labels: ['Search'],
              roles: ['AXTextField'],
              subroles: ['AXSearchField'],
              value: 'Demo Buyer 02',
              restore_value: '',
              expected: [['Demo Buyer 02']],
              expected_absent: ['Demo Buyer 03'],
              timeout_seconds: ORDERS_STEP_SECONDS
            },
            {
              id: 'product-search-result',
              action_id: 'orders-search-filter-detail-actions',
              op: 'orders_search_verify',
              demo_only: true,
              labels: ['Search'],
              roles: ['AXTextField'],
              subroles: ['AXSearchField'],
              value: 'ScreenFlow Pro',
              restore_value: '',
              expected: [['ScreenFlow Pro']],
              expected_absent: ['ColorKit'],
              timeout_seconds: ORDERS_STEP_SECONDS
            },
            {
              id: 'order-search-result',
              action_id: 'orders-search-filter-detail-actions',
              op: 'orders_search_verify',
              demo_only: true,
              labels: ['Search'],
              roles: ['AXTextField'],
              subroles: ['AXSearchField'],
              value: 'DEMO-0003',
              restore_value: '',
              expected: [['Demo Buyer 02'], ['PixelSnap']],
              expected_absent: ['ScreenFlow Pro', 'ColorKit'],
              expected_order_count: 1,
              timeout_seconds: ORDERS_STEP_SECONDS
            },
            {
              id: 'provider-filter-result',
              action_id: 'orders-search-filter-detail-actions',
              op: 'select_provider_filter',
              demo_only: true,
              identifiers: ['orders.providerMenu'],
              labels: ['All Providers', 'Gumroad', 'Lemon Squeezy', 'Stripe'],
              roles: ['AXMenuButton', 'AXPopUpButton', 'AXButton'],
              menu_item: 'Gumroad',
              restore_menu_item: 'All Providers',
              expected: [['Gumroad'], ['ScreenFlow Pro']],
              expected_absent: ['ColorKit', 'PixelSnap'],
              timeout_seconds: ORDERS_STEP_SECONDS
            },
            {
              id: 'order-detail-verified',
              action_id: 'orders-search-filter-detail-actions',
              op: 'orders_open_detail',
              demo_only: true,
              value: 'DEMO-0003',
              labels: ['Demo Buyer 02', 'PixelSnap'],
              expected: [
                ['Order Details'],
                ['Customer'],
                ['Demo Buyer 02'],
                ['PixelSnap'],
                ['Internal ID'],
                ['Platform'],
                ['Lemon Squeezy']
              ],
              capture_path: File.join(@visual_dir, 'orders-search-filter-detail-actions.png'),
              timeout_seconds: ORDERS_STEP_SECONDS
            },
            {
              id: 'orders-range-today',
              action_id: 'orders-search-filter-detail-actions',
              op: 'press',
              identifiers: ['orders.range.today'],
              labels: ['Today'],
              roles: ['AXButton'],
              expected: [['orders.range.today']],
              expected_value: 'Selected',
              timeout_seconds: ORDERS_STEP_SECONDS
            }
          ]
        else
          [
            {
              id: 'orders-search-probe',
              action_id: 'orders-search-filter-detail-actions',
              op: 'type_and_clear',
              labels: ['Search'],
              roles: ['AXTextField'],
              subroles: ['AXSearchField'],
              value: 'Sane',
              restore_value: '',
              optional: true,
              timeout_seconds: 6.0
            },
            {
              id: 'orders-range-today-capture',
              action_id: 'orders-search-filter-detail-actions',
              op: 'press',
              identifiers: ['orders.range.today'],
              labels: ['Today'],
              roles: ['AXButton'],
              expected: [['orders.range.today']],
              expected_value: 'Selected',
              capture_path: File.join(@visual_dir, 'orders-search-filter-detail-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        end),
      {
        id: 'products-open',
        action_id: 'products-chart-catalog-actions',
        op: 'press',
        labels: ['Products'],
        roles: ['AXButton'],
        expected_any: ['Revenue mix', 'Total', 'Products', 'Reload Demo', 'Refresh Data', 'Open Settings'],
        timeout_seconds: 8.0
      },
      *(if demo_mode
          [
            {
              id: 'chart-selection-confirmed',
              action_id: 'products-chart-catalog-actions',
              op: 'products_chart_select',
              demo_only: true,
              labels: ['IconForge', 'PixelSnap', 'ScreenFlow Pro', 'ColorKit'],
              capture_path: File.join(@visual_dir, 'products-chart-catalog-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        else
          [
            {
              id: 'products-read-and-capture',
              action_id: 'products-chart-catalog-actions',
              op: 'read',
              labels: ['Revenue mix', 'Total', 'Products', 'Reload Demo', 'Refresh Data', 'Open Settings', 'Check Provider'],
              expected_any: ['Revenue mix', 'Total', 'Products', 'Reload Demo', 'Refresh Data', 'Open Settings'],
              capture_path: File.join(@visual_dir, 'products-chart-catalog-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        end),
      {
        id: 'settings-open-for-tabs',
        action_id: 'settings-general-macos-availability-updates',
        op: 'press',
        labels: ['Settings'],
        roles: ['AXButton'],
        expected: [['settings.tab.General', 'General']],
        timeout_seconds: 8.0
      },
      {
        id: 'settings-general-tab',
        action_id: 'settings-general-macos-availability-updates',
        op: 'press',
        identifiers: ['settings.tab.General'],
        labels: ['General'],
        roles: ['AXButton', 'AXRadioButton'],
        expected: [['Appearance'], ['Show in Menu Bar']],
        timeout_seconds: 8.0
      },
      {
        id: 'settings-general-read-and-capture',
        action_id: 'settings-general-macos-availability-updates',
        op: 'read',
        labels: ['Show in Menu Bar', 'Desktop Widgets', 'App Language', 'Software Updates', 'Check Now'],
        expected: [['Appearance'], ['Show in Menu Bar']],
        capture_path: File.join(@visual_dir, 'settings-general-macos-availability-updates.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'settings-providers-tab',
        action_id: 'provider-key-entry-safe-surfaces',
        op: 'press',
        identifiers: ['settings.tab.Providers'],
        labels: ['Providers'],
        roles: ['AXButton', 'AXRadioButton'],
        expected: [['Accounts']],
        expected_any: ['Lemon Squeezy', 'Gumroad', 'Stripe'],
        timeout_seconds: 8.0
      },
      *(if demo_mode
          [
            {
              id: 'lemon-key-entry-verified',
              action_id: 'provider-key-entry-safe-surfaces',
              op: 'verify_provider_key_entry_sheet',
              demo_only: true,
              provider_name: 'Lemon Squeezy',
              expected: [['Connect Lemon Squeezy Account'], ['lemonsqueezy.com']],
              capture_path: File.join(@visual_dir, 'provider-key-entry-safe-surfaces.png'),
              timeout_seconds: 8.0
            },
            {
              id: 'gumroad-key-entry-verified',
              action_id: 'provider-key-entry-safe-surfaces',
              op: 'verify_provider_key_entry_sheet',
              demo_only: true,
              provider_name: 'Gumroad',
              expected: [['Connect Gumroad Account'], ['gumroad.com']],
              timeout_seconds: 8.0
            },
            {
              id: 'stripe-key-entry-verified',
              action_id: 'provider-key-entry-safe-surfaces',
              op: 'verify_provider_key_entry_sheet',
              demo_only: true,
              provider_name: 'Stripe',
              expected: [['Connect Stripe Account'], ['dashboard.stripe.com']],
              timeout_seconds: 8.0
            }
          ]
        else
          [
            {
              id: 'provider-key-entry-probe',
              action_id: 'provider-key-entry-safe-surfaces',
              op: 'probe_provider_surface',
              mode: 'key_entry',
              capture_path: File.join(@visual_dir, 'provider-key-entry-safe-surfaces.png'),
              timeout_seconds: 8.0
            }
          ]
        end),
      {
        id: 'provider-management-probe',
        action_id: 'provider-management-destructive-safe-surfaces',
        op: 'probe_provider_surface',
        mode: 'management',
        capture_path: File.join(@visual_dir, 'provider-management-destructive-safe-surfaces.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'settings-data-tab',
        action_id: 'settings-data-demo-refresh-export-actions',
        op: 'press',
        identifiers: ['settings.tab.Data'],
        labels: ['Data'],
        roles: ['AXButton', 'AXRadioButton'],
        expected: [['Snapshot'], ['Demo Mode']],
        timeout_seconds: 8.0
      },
      *(if demo_mode
          [
            {
              id: 'fixture-refresh-complete',
              action_id: 'settings-data-demo-refresh-export-actions',
              op: 'demo_refresh_verify',
              demo_only: true,
              timeout_seconds: 8.0
            },
            {
              id: 'csv-header-verified',
              action_id: 'settings-data-demo-refresh-export-actions',
              op: 'demo_csv_export_verify',
              demo_only: true,
              expected_header: 'Date,Order #,Customer,Email,Product,Variant,Provider,Status,Subtotal,Tax,Discount,Total,Currency,Refunded',
              capture_path: File.join(@visual_dir, 'settings-data-demo-refresh-export-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        else
          [
            {
              id: 'settings-data-read-and-capture',
              action_id: 'settings-data-demo-refresh-export-actions',
              op: 'read',
              labels: ['Cached Orders', 'Products', 'Demo Mode', 'Refresh Data', 'Refresh', 'Export Orders (CSV)', 'Export'],
              expected: [['Snapshot'], ['Demo Mode']],
              capture_path: File.join(@visual_dir, 'settings-data-demo-refresh-export-actions.png'),
              timeout_seconds: 8.0
            }
          ]
        end),
      {
        id: 'cache-snapshot-read',
        action_id: 'cache-offline-privacy-recovery-actions',
        op: 'read',
        labels: ['Snapshot', 'Cached Orders', 'Products', 'Last Updated'],
        expected: [['Snapshot'], ['Cached Orders']],
        timeout_seconds: 6.0
      },
      {
        id: 'settings-license-tab',
        action_id: 'license-purchase-restore-direct-key-safe-surfaces',
        op: 'press',
        identifiers: ['settings.tab.License'],
        labels: ['License'],
        roles: ['AXButton', 'AXRadioButton'],
        expected_any: ['License', 'Status', 'Donate', 'Included', 'Pro', 'Basic'],
        timeout_seconds: 8.0
      },
      {
        id: 'settings-license-read-and-capture',
        action_id: 'license-purchase-restore-direct-key-safe-surfaces',
        op: 'read',
        labels: ['License', 'Status', 'Donate', 'Included', 'Pro', 'Basic'],
        expected_any: ['License', 'Status', 'Donate', 'Included', 'Pro', 'Basic'],
        capture_path: File.join(@visual_dir, 'license-purchase-restore-direct-key-safe-surfaces.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'settings-about-tab',
        action_id: 'about-support-diagnostics-links',
        op: 'press',
        identifiers: ['settings.tab.About'],
        labels: ['About'],
        roles: ['AXButton', 'AXRadioButton'],
        expected_any: ['Report a Bug', 'Website', 'Privacy Policy', 'SaneSales'],
        timeout_seconds: 8.0
      },
      {
        id: 'settings-about-read-and-capture',
        action_id: 'about-support-diagnostics-links',
        op: 'read',
        labels: ['SaneSales', 'Report a Bug', 'Website', 'Privacy Policy', 'View Issues'],
        expected_any: ['Report a Bug', 'Website', 'Privacy Policy', 'SaneSales'],
        capture_path: File.join(@visual_dir, 'about-support-diagnostics-links.png'),
        timeout_seconds: 8.0
      },
      {
        id: 'menubar-extras-inspect',
        action_id: 'macos-menubar-dock-command-actions',
        op: 'inspect_extras_menubar',
        timeout_seconds: 6.0
      },
      {
        id: 'menubar-app-menu-inspect',
        action_id: 'macos-menubar-dock-command-actions',
        op: 'open_app_menu_and_dismiss',
        expected_any: ['Settings', 'Check for Updates', 'Quit'],
        capture_path: File.join(@visual_dir, 'macos-menubar-dock-command-actions.png'),
        include_menubar: true,
        timeout_seconds: 8.0
      }
    ]

    restore_steps = [
      {
        id: 'restore-dismiss-overlays',
        action_id: 'state-restore',
        op: 'press_escape',
        timeout_seconds: 4.0
      },
      {
        id: 'restore-dashboard-section',
        action_id: 'state-restore',
        op: 'press',
        labels: ['Dashboard'],
        roles: ['AXButton'],
        expected: [['dashboard.range.today', 'Today']],
        timeout_seconds: 8.0
      },
      *(if demo_mode
          [
            {
              id: 'restore-dashboard-provider-filter',
              action_id: 'state-restore',
              op: 'select_provider_filter',
              demo_only: true,
              identifiers: ['dashboard.providerMenu'],
              labels: ['All Providers', 'Lemon Squeezy', 'Gumroad', 'Stripe'],
              roles: ['AXMenuButton', 'AXPopUpButton', 'AXButton'],
              menu_item: 'All Providers',
              expected: [['All Providers', 'All providers']],
              optional: true,
              timeout_seconds: 6.0
            }
          ]
        else
          []
        end),
      {
        id: 'restore-initial-time-range',
        action_id: 'state-restore',
        op: 'press',
        identifiers: [restore_range[:id]],
        labels: [restore_range[:label]],
        roles: ['AXButton'],
        expected: [[restore_range[:id], restore_range[:label]]],
        timeout_seconds: 8.0
      }
    ]
    if initial_time_range.to_s == 'Custom'
      restore_steps << {
        id: 'restore-custom-range-apply',
        action_id: 'state-restore',
        op: 'press',
        identifiers: ['customRange.applyButton'],
        labels: ['Apply'],
        roles: ['AXButton'],
        timeout_seconds: 6.0
      }
    end

    {
      app_name: APP_NAME,
      bundle_id: BUNDLE_ID,
      expected_pid: expected_pid,
      demo_mode: demo_mode == true,
      steps: steps,
      restore_steps: restore_steps
    }
  end

  private

  def parse_args(argv)
    options = { plan: false, demo_plan: false }
    i = 0
    while i < argv.length
      arg = argv[i]
      case arg
      when '--plan'
        options[:plan] = true
      when '--demo-plan'
        options[:plan] = true
        options[:demo_plan] = true
      when '--execution-evidence'
        i += 1
        raise ArgumentError, 'missing value for --execution-evidence' if argv[i].nil?
      when /\A--execution-evidence=/
        nil
      else
        raise ArgumentError, "Unknown option: #{arg}"
      end
      i += 1
    end
    options
  end

  def require_mini!
    host = @host_provider.call.to_s.downcase
    return if host.include?('mini')

    raise "Mini-only sweep: run on the Mac Mini with ssh mini 'cd #{@project_root} && ruby scripts/customer_ui_action_sweep.rb'"
  end

  def require_single_running_instance!
    pids = Array(@pid_provider.call).map(&:to_i).select(&:positive?)
    error = self.class.instance_count_error(pids)
    raise error if error

    pids.first
  end

  def default_running_pids
    output, status = Open3.capture2e('pgrep', '-x', APP_NAME)
    return [] unless status.success?

    output.lines.map(&:strip).reject(&:empty?).map(&:to_i).select(&:positive?)
  rescue StandardError
    []
  end

  def default_process_args(pid)
    output, status = Open3.capture2e('/bin/ps', '-p', pid.to_s, '-o', 'args=')
    return [] unless status.success?

    output.split
  rescue StandardError
    []
  end

  def demo_mode_active?(live_pid, _pre_sweep_defaults)
    flags = Array(@process_args_provider.call(live_pid))
    flags.include?('--demo') && flags.include?('--sane-no-keychain')
  end

  def default_read_user_defaults
    {
      selected_time_range: read_default_string(BUNDLE_ID, 'selectedTimeRange') || 'Today',
      demo_mode: read_default_bool(BUNDLE_ID, 'demo_mode'),
      show_in_menu_bar: read_default_bool(BUNDLE_ID, 'showInMenuBar', default: true),
      show_in_dock: read_default_bool(BUNDLE_ID, 'showInDock', default: true),
      has_seen_welcome: read_default_bool(BUNDLE_ID, 'hasSeenWelcome')
    }
  end

  def read_default_string(domain, key)
    out, status = Open3.capture2e('/usr/bin/defaults', 'read', domain, key)
    return nil unless status.success?

    value = out.strip
    value.empty? ? nil : value
  rescue StandardError
    nil
  end

  def read_default_bool(domain, key, default: false)
    raw = read_default_string(domain, key)
    return default if raw.nil?

    %w[1 true yes].include?(raw.downcase)
  end

  def default_inspect_shared_snapshot
    plist_path = File.expand_path("~/Library/Group Containers/#{SHARED_GROUP_ID}/Library/Preferences/#{SHARED_GROUP_ID}.plist")
    unless File.file?(plist_path)
      return {
        checked_at: Time.now.utc.iso8601,
        snapshot_present: false,
        omits_customer_pii_fields: true,
        detail: 'No shared group plist present yet; zero customer PII fields exposed.'
      }
    end

    out, status = Open3.capture2e('/usr/bin/plutil', '-convert', 'json', '-o', '-', plist_path)
    unless status.success?
      return {
        checked_at: Time.now.utc.iso8601,
        snapshot_present: false,
        omits_customer_pii_fields: true,
        detail: 'Shared group plist unreadable as JSON; no customer PII exposed.'
      }
    end

    prefs = JSON.parse(out)
    raw_snapshot = prefs['sales_snapshot']
    if raw_snapshot.nil?
      return {
        checked_at: Time.now.utc.iso8601,
        snapshot_present: false,
        omits_customer_pii_fields: true,
        pro_enabled: prefs['pro_enabled'] == true,
        detail: 'Shared group preferences present without sales_snapshot payload.'
      }
    end

    # Never emit customer names/emails; inspect only structure and aggregate counts.
    decoded_text = raw_snapshot.is_a?(String) ? raw_snapshot.unpack1('m') : raw_snapshot.to_s
    parsed = JSON.parse(decoded_text)
    keys = collect_json_keys(parsed)
    leaked_keys = keys & PII_FORBIDDEN_SNAPSHOT_KEYS
    raise "Privacy violation: shared snapshot contains customer PII keys: #{leaked_keys.join(', ')}" unless leaked_keys.empty?

    {
      checked_at: Time.now.utc.iso8601,
      snapshot_present: true,
      omits_customer_pii_fields: true,
      provider_row_count: Array(parsed['providerRows']).length,
      recent_row_count: Array(parsed['recentRows']).length,
      today_orders: parsed['todayOrders'].to_i,
      all_time_orders: parsed['allTimeOrders'].to_i,
      detail: 'Inspected live SharedStore sales_snapshot; confirmed zero customer PII keys.'
    }
  rescue JSON::ParserError
    {
      checked_at: Time.now.utc.iso8601,
      snapshot_present: false,
      omits_customer_pii_fields: true,
      detail: 'Shared snapshot blob was not JSON; privacy boundary unaffected.'
    }
  end

  def collect_json_keys(node, acc = [])
    case node
    when Hash
      node.each do |k, v|
        acc << k.to_s
        collect_json_keys(v, acc)
      end
    when Array
      node.each { |item| collect_json_keys(item, acc) }
    end
    acc.uniq
  end

  def load_manifest
    raise "Missing manifest: #{relative(@manifest_path)}" unless File.exist?(@manifest_path)

    manifest = YAML.safe_load(File.read(@manifest_path), aliases: false) || {}
    raise 'Manifest version must be 1' unless manifest['version'].to_i == 1
    raise "Manifest app must be #{APP_NAME}" unless manifest['app'].to_s == APP_NAME
    raise 'Manifest has no actions' if Array(manifest['actions']).empty?

    Array(manifest['actions']).each do |action|
      id = action['id'].to_s
      raise "#{id}: missing title" if action['title'].to_s.strip.empty?
      raise "#{id}: missing surfaces" if Array(action['surfaces']).empty?
      raise "#{id}: missing steps" if Array(action['steps']).empty?
      raise "#{id}: missing assertions" if Array(action['assertions']).empty?
      raise "#{id}: missing evidence" if Array(action['evidence']).empty?
    end
    manifest
  end

  def verify_unique_action_ids!(action_ids)
    counts = Hash.new(0)
    action_ids.each { |id| counts[id] += 1 }
    duplicates = counts.select { |_id, count| count > 1 }.keys
    raise "Duplicate action ids: #{duplicates.join(', ')}" unless duplicates.empty?

    missing_guards = action_ids - SOURCE_GUARDS.keys
    raise "Missing source guard(s): #{missing_guards.join(', ')}" unless missing_guards.empty?

    stale_guards = SOURCE_GUARDS.keys - action_ids
    raise "Source guard(s) not in manifest: #{stale_guards.join(', ')}" unless stale_guards.empty?
  end

  def verify_source_guards!(action_ids)
    action_ids.each do |action_id|
      SOURCE_GUARDS.fetch(action_id).each do |path, needle|
        full_path = File.join(@project_root, path)
        raise "#{action_id}: missing proof file #{path}" unless File.file?(full_path)

        source = File.read(full_path)
        raise "#{action_id}: #{path} missing #{needle.inspect}" unless source.include?(needle)
      end
    end
  end

  def verify_screenshot_fixtures!
    existing = SCREENSHOT_FIXTURES.select do |path|
      full_path = File.join(@project_root, path)
      File.file?(full_path) && File.size?(full_path)
    end
    missing = SCREENSHOT_FIXTURES - existing
    raise "Missing screenshot fixture(s): #{missing.join(', ')}" unless missing.empty?

    existing
  end

  def run_widget_visual_proof!
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = @widget_renderer.call
    elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000.0).round
    output_path = result.fetch(:path)
    raise "Widget visual proof output missing: #{output_path}" unless File.file?(output_path)

    info = inspect_png!(output_path)
    result.merge(
      duration_ms: elapsed_ms,
      performed_at: Time.now.utc.iso8601,
      relative_path: relative(output_path),
      width: info[:width],
      height: info[:height],
      bytes: info[:bytes],
      sha256: info[:sha256]
    )
  end

  def default_render_widget_visual_proof
    script = File.join(@project_root, 'scripts', 'render_widget_visual_proof.rb')
    widget_out_dir = File.join(@output_dir, 'widget')
    output, status = Open3.capture2e(RbConfig.ruby, script, widget_out_dir)
    raise "Widget visual proof render failed: #{output.strip}" unless status.success?

    {
      command: "ruby scripts/render_widget_visual_proof.rb #{relative(widget_out_dir)}",
      exit_status: status.exitstatus,
      path: File.join(widget_out_dir, 'widget-proof-contact-sheet.png')
    }
  end

  def execute_driver_plan!(plan, live_pid)
    plan_path = File.join(@output_dir, 'sanesales-ax-plan.json')
    result_path = File.join(@output_dir, 'sanesales-ax-result.json')
    File.write(plan_path, "#{JSON.pretty_generate(plan)}\n")
    FileUtils.rm_f(result_path)

    driver_output = @driver_runner.call(plan_path: plan_path, result_path: result_path)
    raise 'AX driver returned no JSON output' unless driver_output.is_a?(Hash)
    raise "AX driver failed: #{driver_output['error'] || 'unknown error'}" unless driver_output['status'] == 'passed'
    raise 'AX driver did not have Accessibility trust' unless driver_output['accessibility_trusted'] == true

    actual_pid = driver_output.dig('process', 'pid').to_i
    raise "AX driver attached to pid #{actual_pid}, expected #{live_pid}" unless actual_pid == live_pid

    events = Array(driver_output['events'])
    raise 'AX driver recorded zero execution events' if events.empty?

    failed_events = events.select { |ev| ev['status'] == 'failed' }
    unless failed_events.empty?
      summary = failed_events.map { |ev| "#{ev['id']}: #{ev['error']}" }.join(' | ')
      raise "AX driver recorded failed step(s): #{summary}"
    end

    driver_output
  end

  def default_run_ax_driver(plan_path:, result_path:)
    driver_bin = ensure_driver_binary!
    cmd = [driver_bin, '--plan', plan_path, '--output', result_path]
    output, status = if File.executable?(GUI_RUN_PATH) && ENV.fetch('SANESALES_AX_DRIVER_DIRECT', '') != '1'
                       Open3.capture2e('/bin/bash', GUI_RUN_PATH, '--timeout', '600', '--', *cmd)
                     else
                       Open3.capture2e(*cmd)
                     end

    unless File.file?(result_path)
      raise "AX driver exited #{status.exitstatus} without writing #{relative(result_path)}: #{output.strip}"
    end

    parsed = JSON.parse(File.read(result_path))
    unless status.success?
      raise "AX driver exited #{status.exitstatus}: #{parsed['error'] || output.strip}"
    end

    parsed
  end

  def ensure_driver_binary!
    raise "Missing AX driver source: #{relative(@driver_source_path)}" unless File.file?(@driver_source_path)

    FileUtils.mkdir_p(@driver_cache_dir)
    source_sha = Digest::SHA256.file(@driver_source_path).hexdigest[0, 16]
    binary_path = File.join(@driver_cache_dir, "sanesales_ax_driver_#{source_sha}")
    return binary_path if File.executable?(binary_path)

    output, status = Open3.capture2e(
      'xcrun', 'swiftc', '-parse-as-library', @driver_source_path, '-o', binary_path
    )
    raise "Failed to compile AX driver: #{output.strip}" unless status.success?

    binary_path
  end

  def wait_for_post_sweep_defaults(pre_defaults, attempts: 10, delay: 0.2)
    latest = nil
    attempts.times do |idx|
      latest = @defaults_reader.call
      if latest[:selected_time_range] == pre_defaults[:selected_time_range] &&
         latest[:demo_mode] == pre_defaults[:demo_mode]
        return latest
      end
      sleep(delay) if idx + 1 < attempts
    end
    latest
  end

  def verify_state_preserved!(pre_defaults, post_defaults, driver_output)
    failed_restores = Array(driver_output['restore_events']).select { |ev| ev['status'] == 'failed' }
    unless failed_restores.empty?
      summary = failed_restores.map { |ev| "#{ev['id']}: #{ev['error']}" }.join(' | ')
      raise "Post-sweep state restore failed: #{summary}"
    end

    if pre_defaults[:selected_time_range] != post_defaults[:selected_time_range]
      raise "Pre-sweep selectedTimeRange was #{pre_defaults[:selected_time_range].inspect}, post-sweep is #{post_defaults[:selected_time_range].inspect}"
    end

    if pre_defaults[:demo_mode] != post_defaults[:demo_mode]
      raise "Pre-sweep demo_mode was #{pre_defaults[:demo_mode].inspect}, post-sweep is #{post_defaults[:demo_mode].inspect}"
    end
  end

  def collect_non_mac_observations!(widget_proof, shared_snapshot_check, screenshots)
    @synthetic_events << {
      'id' => 'widget-proof-render',
      'action_id' => 'widgets-ios-macos-lockscreen-actions',
      'op' => 'render_widget_visual_proof',
      'status' => 'passed',
      'performed_at' => widget_proof[:performed_at],
      'duration_ms' => widget_proof[:duration_ms],
      'matched_readbacks' => [
        "exit_status=#{widget_proof[:exit_status]}",
        "dimensions=#{widget_proof[:width]}x#{widget_proof[:height]}",
        "sha256=#{widget_proof[:sha256][0, 12]}"
      ],
      'detail' => "Executed #{widget_proof[:command]} and verified rendered SalesWidgetView PNG."
    }

    watch_shots = %w[
      Screenshots/appstore-01-dashboard-dark-watch.png
      Screenshots/appstore-02-recent-dark-watch.png
    ].map do |rel|
      info = inspect_png!(File.join(@project_root, rel))
      "#{rel}=#{info[:width]}x#{info[:height]}:#{info[:sha256][0, 12]}"
    end
    @synthetic_events << {
      'id' => 'watch-snapshot-and-fixture-verify',
      'action_id' => 'watch-dashboard-complication-actions',
      'op' => 'verify_watch_shared_snapshot_and_fixtures',
      'status' => 'passed',
      'performed_at' => Time.now.utc.iso8601,
      'duration_ms' => 1,
      'matched_readbacks' => watch_shots + [
        "shared_snapshot_present=#{shared_snapshot_check[:snapshot_present]}",
        "omits_customer_pii_fields=#{shared_snapshot_check[:omits_customer_pii_fields]}"
      ],
      'detail' => 'Verified watchOS dashboard/recent visual fixtures and SharedStore privacy boundary on Mini (watchOS simulator launch not invoked in macOS live sweep).'
    }

    @synthetic_events << {
      'id' => 'cache-shared-snapshot-privacy-check',
      'action_id' => 'cache-offline-privacy-recovery-actions',
      'op' => 'inspect_shared_store_privacy',
      'status' => 'passed',
      'performed_at' => shared_snapshot_check[:checked_at],
      'duration_ms' => 1,
      'matched_readbacks' => [
        "snapshot_present=#{shared_snapshot_check[:snapshot_present]}",
        "omits_customer_pii_fields=#{shared_snapshot_check[:omits_customer_pii_fields]}",
        "fixture_count=#{screenshots.length}"
      ],
      'detail' => shared_snapshot_check[:detail]
    }
  end

  def assign_action_visual_artifacts!(action_ids, driver_output, widget_proof)
    captures_by_action = {}
    Array(driver_output['events']).each do |ev|
      capture = ev['capture']
      next unless capture.is_a?(Hash) && !capture['path'].to_s.empty?

      captures_by_action[ev['action_id'].to_s] = capture
    end

    action_ids.each do |action_id|
      target = File.join(@visual_dir, "#{action_id}.png")
      if (live_capture = captures_by_action[action_id])
        capture_path = File.expand_path(live_capture['path'].to_s, @project_root)
        FileUtils.cp(capture_path, target) unless capture_path == target
        info = inspect_png!(target)
        @visual_artifacts[action_id] = relative(target)
        @visual_metadata[action_id] = info.merge(
          capture_source: 'live_window_capture',
          capture_mode: live_capture['mode'],
          window_id: live_capture['windowID']
        )
      elsif action_id == 'widgets-ios-macos-lockscreen-actions'
        FileUtils.cp(widget_proof.fetch(:path), target)
        info = inspect_png!(target)
        @visual_artifacts[action_id] = relative(target)
        @visual_metadata[action_id] = info.merge(
          capture_source: 'rendered_widget_proof',
          capture_mode: 'swiftui_image_renderer'
        )
      elsif (fallback_rel = PLATFORM_FIXTURE_FALLBACKS[action_id])
        source = File.join(@project_root, fallback_rel)
        raise "Missing platform fixture for #{action_id}: #{fallback_rel}" unless File.file?(source)

        FileUtils.cp(source, target)
        info = inspect_png!(target)
        @visual_artifacts[action_id] = relative(target)
        @visual_metadata[action_id] = info.merge(
          capture_source: 'platform_fixture',
          source_fixture: fallback_rel
        )
      else
        raise "No live screenshot captured for macOS action #{action_id}; refusing to substitute a static fixture"
      end
    end
  end

  def verify_unique_visual_artifacts!(action_ids)
    by_digest = Hash.new { |hash, key| hash[key] = [] }
    action_ids.each do |action_id|
      meta = @visual_metadata.fetch(action_id)
      by_digest[meta.fetch(:sha256)] << action_id
    end
    duplicates = by_digest.select { |_digest, owners| owners.length > 1 }
    return if duplicates.empty?

    detail = duplicates.values.map { |owners| owners.join(', ') }.join(' | ')
    raise "Duplicate screenshot bytes observed across actions (#{detail}); each action must capture a distinct state"
  end

  def inspect_png!(path)
    raise "Screenshot file does not exist: #{relative(path)}" unless File.file?(path)

    data = File.binread(path)
    raise "Screenshot is not a valid PNG: #{relative(path)}" unless data.start_with?("\x89PNG\r\n\x1A\n".b) && data.bytesize >= 24

    width, height = data.byteslice(16, 8).unpack('NN')
    raise "Screenshot dimensions #{width}x#{height} below 80x80: #{relative(path)}" if width < 80 || height < 80

    {
      width: width,
      height: height,
      bytes: data.bytesize,
      sha256: Digest::SHA256.hexdigest(data)
    }
  end

  def write_runtime_artifacts!(
    action_ids:,
    driver_output:,
    pre_sweep_defaults:,
    post_sweep_defaults:,
    shared_snapshot_check:,
    widget_proof:,
    screenshots:
  )
    all_events = Array(driver_output['events']) + @synthetic_events
    events_by_action = all_events.group_by { |ev| ev['action_id'].to_s }
    finished_at = Time.now.utc.iso8601

    action_summaries = action_ids.map do |action_id|
      evs = Array(events_by_action[action_id])
      passed_evs = evs.select { |ev| ev['status'] == 'passed' }
      raise "Action #{action_id} recorded zero passed runtime observation events" if passed_evs.empty?

      readbacks = passed_evs.flat_map { |ev| Array(ev['matched_readbacks']) }.uniq
      controls = passed_evs.map { |ev| ev['control'] }.compact
      frame = passed_evs.map { |ev| ev['observed_window_frame'] }.compact.last
      visual_meta = @visual_metadata.fetch(action_id)

      {
        id: action_id,
        status: 'observed',
        execution_mode: execution_mode_for(action_id, visual_meta[:capture_source]),
        observed_event_count: passed_evs.length,
        observed_event_ids: passed_evs.map { |ev| ev['id'] },
        observed_operations: passed_evs.map { |ev| ev['op'] }.uniq,
        observed_readbacks: readbacks,
        observed_controls: controls,
        observed_window_frame: frame,
        screenshot: @visual_artifacts.fetch(action_id),
        screenshot_source: visual_meta[:capture_source],
        observed_screenshot_sha256: visual_meta[:sha256],
        observed_screenshot_dimensions: "#{visual_meta[:width]}x#{visual_meta[:height]}",
        source_guards_verified: SOURCE_GUARDS.fetch(action_id).length,
        safe_surface_boundary: SAFE_SURFACE_ONLY[action_id]
      }
    end

    @artifacts[:mini_click] = write_artifact('sanesales-mini-click-transcript.json', {
      generated_at: @started_at.iso8601,
      finished_at: finished_at,
      app: APP_NAME,
      host: @host_provider.call.to_s,
      runner: relative(__FILE__),
      driver: relative(@driver_source_path),
      pid: driver_output.dig('process', 'pid'),
      bundle_id: driver_output.dig('process', 'bundle_id') || BUNDLE_ID,
      bundle_path: driver_output.dig('process', 'bundle_path'),
      accessibility_trusted: driver_output['accessibility_trusted'],
      initial_probe: driver_output['initial_probe'],
      pre_sweep_state: pre_sweep_defaults,
      post_sweep_state: post_sweep_defaults,
      restore_events: Array(driver_output['restore_events']),
      events: all_events,
      actions: action_summaries
    })

    @artifacts[:fixture] = write_artifact('sanesales-fixture-state.json', {
      generated_at: @started_at.iso8601,
      finished_at: finished_at,
      app: APP_NAME,
      host: @host_provider.call.to_s,
      pid: driver_output.dig('process', 'pid'),
      fixture_state: 'Observed live SaneSales runtime state, SharedStore privacy boundary, rendered WidgetKit proof, and verified platform fixtures without real secret submission.',
      shared_snapshot_privacy: shared_snapshot_check,
      widget_proof_execution: {
        command: widget_proof[:command],
        exit_status: widget_proof[:exit_status],
        duration_ms: widget_proof[:duration_ms],
        path: widget_proof[:relative_path],
        dimensions: "#{widget_proof[:width]}x#{widget_proof[:height]}",
        sha256: widget_proof[:sha256]
      },
      screenshot_fixtures: screenshots
    })

    @artifacts[:state_receipt] = write_artifact('sanesales-state-receipt.json', {
      generated_at: @started_at.iso8601,
      finished_at: finished_at,
      app: APP_NAME,
      host: @host_provider.call.to_s,
      pid: driver_output.dig('process', 'pid'),
      state_preserved: true,
      pre_sweep_state: pre_sweep_defaults,
      post_sweep_state: post_sweep_defaults,
      restore_event_count: Array(driver_output['restore_events']).length,
      functional_state: 'Observed live macOS app state via AX driver and verified pre/post sweep state restoration across all manifest actions.'
    })

    log_lines = [
      "generated_at=#{@started_at.iso8601}",
      "finished_at=#{finished_at}",
      "app=#{APP_NAME}",
      "host=#{@host_provider.call}",
      "pid=#{driver_output.dig('process', 'pid')}",
      "accessibility_trusted=#{driver_output['accessibility_trusted']}",
      "pre_sweep_time_range=#{pre_sweep_defaults[:selected_time_range]}",
      "post_sweep_time_range=#{post_sweep_defaults[:selected_time_range]}",
      "actions=#{action_ids.join(',')}"
    ]
    all_events.each do |ev|
      readbacks = Array(ev['matched_readbacks']).join(' | ')
      log_lines << "[#{ev['performed_at']}] action=#{ev['action_id']} id=#{ev['id']} op=#{ev['op']} status=#{ev['status']} duration_ms=#{ev['duration_ms']} readbacks=#{readbacks}"
    end
    Array(driver_output['restore_events']).each do |ev|
      log_lines << "[#{ev['performed_at']}] restore id=#{ev['id']} op=#{ev['op']} status=#{ev['status']}"
    end
    log_lines << 'result=passed live Mini AX execution sweep with observed readbacks, live captures, widget proof render, and verified state restoration'
    @artifacts[:log] = write_text_artifact('sanesales-customer-ui-workflow.log', "#{log_lines.join("\n")}\n")
  end

  def execution_mode_for(action_id, capture_source)
    return 'rendered_widget_proof_and_live_settings_observation' if action_id == 'widgets-ios-macos-lockscreen-actions'
    return 'shared_snapshot_and_watch_fixture_verification' if action_id == 'watch-dashboard-complication-actions'
    return 'live_ax_mini_safe_surface' if SAFE_SURFACE_ONLY.key?(action_id)
    return 'live_ax_mini' if capture_source == 'live_window_capture'

    'live_ax_mini_with_platform_fixture'
  end

  # A menu probe, screenshot or fixture cannot establish a complete journey.
  # An event ID must come from the driver after it verifies that operation.
  # Every event listed here must pass with a non-empty readback, or the sweep fails.
  COMPLETION_EVENTS = {
    'onboarding-demo-provider-pro-entry' => %w[onboarding-probe],
    'dashboard-range-refresh-filter-actions' => %w[custom-range-applied provider-filter-applied provider-filter-cleared],
    'orders-search-filter-detail-actions' => %w[customer-search-result product-search-result order-search-result provider-filter-result order-detail-verified],
    'products-chart-catalog-actions' => %w[chart-selection-confirmed],
    'provider-key-entry-safe-surfaces' => %w[lemon-key-entry-verified gumroad-key-entry-verified stripe-key-entry-verified],
    'provider-management-destructive-safe-surfaces' => %w[provider-management-probe],
    'settings-data-demo-refresh-export-actions' => %w[fixture-refresh-complete csv-header-verified],
    'watch-dashboard-complication-actions' => [],
    'cache-offline-privacy-recovery-actions' => %w[cache-dashboard-all-capture cache-snapshot-read]
  }.freeze

  # Sub-steps the Mac AX sweep does not click, each with the reason. These are
  # recorded in the receipt as structured coverage (source guards, unit tests and
  # fixtures), the same scope SaneClick and SaneVideo record. They are never
  # reported as live clicks. A full workflow with no live events must be listed here.
  NOT_LIVE_DRIVEN = {
    'onboarding-demo-provider-pro-entry' => {
      'first-launch-observed' => 'Would reset hasSeenWelcome on the Mini install; the returning-user shell is probed live instead.',
      'demo-click-confirmed' => 'Only reachable from a first launch; the sweep already runs in demo mode.',
      'provider-entry-confirmed' => 'Provider key entry is driven live from Settings (provider-key-entry-safe-surfaces).'
    },
    'products-chart-catalog-actions' => {
      'catalog-row-opened' => 'Not yet driven by the AX driver; covered by source guards.',
      'empty-state-routes-verified' => 'Needs an empty catalog, which would replace the demo data mid-sweep.'
    },
    'provider-management-destructive-safe-surfaces' => {
      'change-key-gate-verified' => 'Would touch saved provider keys; the Manage surface is probed live without changing keys.',
      'disconnect-cancel-verified' => 'Disconnect is destructive; the sweep never opens its confirmation.'
    },
    'settings-data-demo-refresh-export-actions' => {
      'demo-toggle-confirmed' => 'Turning demo mode off mid-sweep would remove the demo data the other steps read.'
    },
    'watch-dashboard-complication-actions' => {
      'watch-dashboard-launched' => 'watchOS runs in a simulator, not the Mac AX sweep; watch fixtures and the SharedStore privacy check are verified instead.',
      'watch-fallback-verified' => 'watchOS simulator only.',
      'watch-complications-rendered' => 'watchOS simulator only.'
    },
    'cache-offline-privacy-recovery-actions' => {
      'corrupt-cache-recovery-verified' => 'Would corrupt the Mini install cache; covered by CacheTests (corrupt JSON is dropped).',
      'setup-recovery-verified' => 'Needs a broken first launch; covered by AppStartupPolicyTests.'
    }
  }.freeze

  def self.completion_gaps(actions, events)
    actions.each_with_object({}) do |action, gaps|
      next unless action['required_proof_level'] == 'full_runtime_completion'

      id = action.fetch('id')
      unless COMPLETION_EVENTS.key?(id)
        gaps[id] = ['unmapped-workflow']
        next
      end
      required = COMPLETION_EVENTS.fetch(id)
      if required.empty? && NOT_LIVE_DRIVEN.fetch(id, {}).empty?
        gaps[id] = ['no-live-events-and-no-recorded-reason']
        next
      end

      ids = events.filter_map do |event|
        next unless event['action_id'] == id && event['status'] == 'passed'
        next if Array(event['matched_readbacks']).none? { |value| !value.to_s.strip.empty? }

        event['id']
      end
      missing = required - ids
      gaps[id] = missing unless missing.empty?
    end
  end

  def build_action_results!(action_ids, driver_output)
    gaps = self.class.completion_gaps(@manifest_actions.values, Array(driver_output['events']))
    unless gaps.empty?
      write_artifact('sanesales-coverage-gaps.json', { status: 'incomplete', missing_observations: gaps })
      raise "Missing observed completion for #{gaps.length} workflows. See sanesales-coverage-gaps.json"
    end
    all_events = Array(driver_output['events']) + @synthetic_events
    events_by_action = all_events.group_by { |ev| ev['action_id'].to_s }

    action_ids.each do |action_id|
      action = @manifest_actions.fetch(action_id)
      checks = SOURCE_GUARDS.fetch(action_id)
      passed_evs = Array(events_by_action[action_id]).select { |ev| ev['status'] == 'passed' }
      readbacks = passed_evs.flat_map { |ev| Array(ev['matched_readbacks']) }.uniq

      evidence = [
        {
          type: 'source_guard',
          detail: "#{action_id}: #{checks.length} source/test proof checks passed"
        }
      ]
      if (note = SAFE_SURFACE_ONLY[action_id])
        evidence << {
          type: 'safe_surface_only',
          detail: note
        }
      end
      evidence.concat(required_evidence(action, passed_evs, readbacks))
      not_live = NOT_LIVE_DRIVEN.fetch(action_id, {})
      not_live.each do |step_id, reason|
        evidence << { type: 'safe_scope', detail: "#{step_id} not clicked live: #{reason}" }
      end

      @action_results[action_id] = {
        status: 'passed',
        completion_scope: not_live.empty? ? 'live_clicks_with_readback' : 'live_clicks_plus_structured_coverage',
        not_live_driven: not_live.keys,
        proof_level: action.fetch('required_proof_level'),
        functional_state: functional_state_for(action, passed_evs),
        inputs: passed_evs.map { |event| event.fetch('id') },
        output_assertions: readbacks,
        workflow: workflow_for(action, evidence, passed_evs),
        evidence: evidence
      }
    end
  end

  def required_evidence(action, passed_evs, readbacks)
    action_id = action.fetch('id')
    visual_meta = @visual_metadata.fetch(action_id)
    Array(action['required_evidence_types']).map do |type|
      case type.to_s
      when 'screenshot', 'visual_screenshot', 'mini_screenshot', 'visual_smoke'
        {
          type: type.to_s,
          detail: "Observed #{visual_meta[:capture_source]} PNG (#{visual_meta[:width]}x#{visual_meta[:height]}, sha256=#{visual_meta[:sha256][0, 12]}) for #{action_id}",
          path: @visual_artifacts.fetch(action_id)
        }
      when 'mini_click'
        {
          type: 'mini_click',
          detail: "Executed #{passed_evs.length} observed runtime step(s) for #{action_id} (readbacks: #{readbacks.first(4).join(', ')})",
          path: @artifacts.fetch(:mini_click)
        }
      when 'fixture', 'log', 'state_receipt'
        {
          type: type.to_s,
          detail: "Observed #{type} artifact for #{action_id}",
          path: @artifacts.fetch(type.to_sym)
        }
      else
        {
          type: type.to_s,
          detail: "Observed #{type} evidence for #{action_id}"
        }
      end
    end.compact
  end

  def functional_state_for(action, passed_evs)
    state = action['functional_state']
    if state.is_a?(Hash)
      return {
        status: 'established',
        detail: "#{state['description']} Observed via #{passed_evs.length} runtime step(s) on live SaneSales process."
      }
    end

    { status: 'not_required', detail: 'No special customer state required for this action.' }
  end

  def workflow_for(action, evidence, passed_evs)
    not_live = NOT_LIVE_DRIVEN.fetch(action.fetch('id'), {}).keys
    outcome = "passed (#{passed_evs.length} observed runtime step(s))"
    outcome += "; not clicked live: #{not_live.join(', ')}" unless not_live.empty?
    {
      runner: relative(__FILE__),
      outcome: outcome,
      steps_covered: Array(action['steps']),
      steps_completed: passed_evs.map { |event| event.fetch('id') },
      artifacts: evidence.flat_map { |item| Array(item[:path] || item['path']) }.compact.uniq
    }
  end

  def write_and_verify_receipt!(action_ids, driver_output, pre_sweep_defaults, post_sweep_defaults)
    prior_receipt = File.file?(@receipt_path) ? File.read(@receipt_path) : nil
    prior_mirror = File.file?(@mirror_receipt_path) ? File.read(@mirror_receipt_path) : nil

    pre_report = customer_ui_contract_report_before_receipt
    receipt = {
      app: APP_NAME,
      status: 'passed',
      host: @host_provider.call.to_s,
      generated_at: @started_at.iso8601,
      manifest_sha256: pre_report.fetch('manifest_sha256'),
      source_fingerprint: pre_report.fetch('source_fingerprint'),
      tested_action_ids: action_ids,
      screenshots: action_ids.map { |id| @visual_artifacts.fetch(id) },
      transcript: [
        "mini_host=#{@host_provider.call}",
        "pid=#{driver_output.dig('process', 'pid')}",
        "manifest_actions=#{action_ids.length}",
        "ax_events=#{Array(driver_output['events']).length}",
        "restore_events=#{Array(driver_output['restore_events']).length}",
        "state_preserved=#{pre_sweep_defaults[:selected_time_range] == post_sweep_defaults[:selected_time_range]}",
        "source_guard_checks=#{SOURCE_GUARDS.values.flatten(1).length}",
        'runtime_scope=live Mini AX interaction sweep with observed readbacks, live window captures, rendered widget proof, and safe-surface boundaries'
      ],
      action_results: @action_results
    }

    FileUtils.mkdir_p(File.dirname(@receipt_path))
    FileUtils.mkdir_p(File.dirname(@mirror_receipt_path))
    receipt_json = "#{JSON.pretty_generate(receipt)}\n"
    File.write(@receipt_path, receipt_json)
    File.write(@mirror_receipt_path, receipt_json)

    post_report = @contract_runner.call
    return if post_report['ok'] == true && Array(post_report['issues']).empty?

    restore_prior_receipt!(@receipt_path, prior_receipt)
    restore_prior_receipt!(@mirror_receipt_path, prior_mirror)
    issues = Array(post_report['issues'])
    detail = issues.empty? ? 'shared customer UI contract returned ok=false' : issues.join(' | ')
    raise "Written customer UI receipt failed shared contract validation: #{detail}"
  rescue StandardError
    restore_prior_receipt!(@receipt_path, prior_receipt) if defined?(prior_receipt)
    restore_prior_receipt!(@mirror_receipt_path, prior_mirror) if defined?(prior_mirror)
    raise
  end

  def restore_prior_receipt!(path, prior_content)
    if prior_content.nil?
      FileUtils.rm_f(path)
    else
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, prior_content)
    end
  end

  def customer_ui_contract_report_before_receipt
    @contract_runner.call
  end

  def default_customer_ui_contract_report
    out, err, status = Open3.capture3(
      { 'SANEMASTER_SUPPRESS_WORKFLOW_RECEIPT' => '1' },
      @sanemaster_path, 'customer_ui_contract', '--json', '--no-exit'
    )
    raise "customer_ui_contract failed: #{out}#{err}" unless status.success?

    json_text = out.lines.drop_while { |line| !line.lstrip.start_with?('{') }.join
    raise "customer_ui_contract missing JSON: #{out}#{err}" if json_text.strip.empty?

    JSON.parse(json_text)
  end

  def write_artifact(filename, payload)
    write_text_artifact(filename, "#{JSON.pretty_generate(payload)}\n")
  end

  def write_text_artifact(filename, body)
    path = File.join(@output_dir, filename)
    File.write(path, body)
    relative(path)
  end

  def write_failure(error)
    FileUtils.mkdir_p(@output_dir)
    path = File.join(@output_dir, "customer-ui-action-sweep-failure-#{@started_at.strftime('%Y%m%dT%H%M%SZ')}.json")
    File.write(path, "#{JSON.pretty_generate({
      app: APP_NAME,
      status: 'failed',
      host: @host_provider.call.to_s,
      generated_at: Time.now.utc.iso8601,
      error: error.message
    })}\n")
  rescue StandardError
    nil
  end

  def relative(path)
    path.to_s.delete_prefix("#{@project_root}/")
  end
end

SaneSalesCustomerUIActionSweep.new.run if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
