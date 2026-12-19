#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'
require 'yaml'
require_relative 'customer_ui_action_sweep'

CONTRACT_PATH = File.expand_path('~/SaneApps/infra/SaneProcess/scripts/sanemaster/customer_ui_contract.rb')
TEST_FRAMEWORK_PATH = File.expand_path('~/SaneApps/infra/SaneProcess/scripts/hooks/test/test_framework.rb')

require TEST_FRAMEWORK_PATH
require CONTRACT_PATH

include TestFramework

class ContractHarness
  include SaneMasterModules::CustomerUIContract

  def current_saneprocess_config
    { 'name' => 'SaneSales' }
  end

  def metadata_value(config, key)
    config[key]
  end
end

# Build a minimal valid PNG with distinct pixel payload per seed (no ImageMagick/sips needed).
def make_valid_png(width:, height:, seed:)
  require 'zlib'

  chunk = lambda do |type, data|
    [data.bytesize].pack('N') + type + data + [Zlib.crc32(type + data)].pack('N')
  end

  ihdr = [width, height, 8, 2, 0, 0, 0].pack('NNCCCCC')
  # Each scanline: filter byte 0 + width * 3 RGB bytes; vary pixel color by seed so SHA256 differs.
  r = (seed * 37 + 23) % 256
  g = (seed * 73 + 61) % 256
  b = (seed * 113 + 97) % 256
  row = "\x00".b + ([r, g, b].pack('CCC') * width)
  raw = row * height
  idat = Zlib::Deflate.deflate(raw)

  "\x89PNG\r\n\x1A\n".b + chunk.call('IHDR', ihdr) + chunk.call('IDAT', idat) + chunk.call('IEND', ''.b)
end

def build_isolated_repo(dir)
  real_root = SaneSalesCustomerUIActionSweep::PROJECT_ROOT
  FileUtils.mkdir_p(File.join(dir, 'Tests'))
  FileUtils.mkdir_p(File.join(dir, 'scripts'))
  FileUtils.mkdir_p(File.join(dir, 'Screenshots'))
  FileUtils.mkdir_p(File.join(dir, 'outputs', 'customer-ui', 'widget'))

  FileUtils.cp(File.join(real_root, 'Tests', 'CustomerUIActions.yml'), File.join(dir, 'Tests', 'CustomerUIActions.yml'))
  FileUtils.cp(File.join(real_root, 'scripts', 'customer_ui_ax_driver.swift'), File.join(dir, 'scripts', 'customer_ui_ax_driver.swift'))
  FileUtils.cp(File.join(real_root, 'scripts', 'customer_ui_action_sweep.rb'), File.join(dir, 'scripts', 'customer_ui_action_sweep.rb'))

  # Materialize minimal files satisfying SOURCE_GUARDS so real source files are never mutated.
  by_file = Hash.new { |h, k| h[k] = [] }
  SaneSalesCustomerUIActionSweep::SOURCE_GUARDS.each_value do |checks|
    checks.each { |rel, needle| by_file[rel] << needle }
  end
  by_file.each do |rel, needles|
    abs = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(abs))
    File.write(abs, "#{needles.uniq.join("\n")}\n")
  end

  # Create distinct valid PNG fixtures for all declared SCREENSHOT_FIXTURES.
  SaneSalesCustomerUIActionSweep::SCREENSHOT_FIXTURES.each_with_index do |rel, idx|
    abs = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(abs))
    File.binwrite(abs, make_valid_png(width: 120, height: 90, seed: idx + 1))
  end
end

def stub_driver_runner(pid:, duplicate_capture: false, fail_step_id: nil, trusted: true)
  seed = 100
  lambda do |plan_path:, result_path:|
    plan = JSON.parse(File.read(plan_path))
    events = []
    first_capture_bytes = nil

    plan.fetch('steps').each do |step|
      if fail_step_id && step['id'] == fail_step_id
        events << {
          'id' => step['id'],
          'action_id' => step['action_id'],
          'op' => step['op'],
          'status' => 'failed',
          'performed_at' => Time.now.utc.iso8601,
          'duration_ms' => 15,
          'matched_readbacks' => [],
          'error' => "Simulated AX failure on #{fail_step_id}"
        }
        payload = {
          'status' => 'failed',
          'started_at' => Time.now.utc.iso8601,
          'finished_at' => Time.now.utc.iso8601,
          'host' => 'Stephans-Mac-mini.local',
          'accessibility_trusted' => trusted,
          'process' => { 'pid' => pid, 'bundle_id' => 'com.sanesales.app', 'localized_name' => 'SaneSales', 'bundle_path' => '/Applications/SaneSales.app', 'is_active' => true },
          'events' => events,
          'restore_events' => [{ 'id' => 'restore-dismiss-overlays', 'action_id' => 'state-restore', 'op' => 'press_escape', 'status' => 'passed', 'performed_at' => Time.now.utc.iso8601, 'duration_ms' => 5, 'matched_readbacks' => ['escape_sent'] }],
          'error' => "Simulated AX failure on #{fail_step_id}"
        }
        File.write(result_path, JSON.pretty_generate(payload))
        return payload
      end

      capture = nil
      if step['capture_path'] && step['op'] != 'probe_welcome_or_main_shell'
        seed += 1
        png = if duplicate_capture && first_capture_bytes
                first_capture_bytes
              else
                bytes = make_valid_png(width: 240, height: 180, seed: seed)
                first_capture_bytes ||= bytes
                bytes
              end
        FileUtils.mkdir_p(File.dirname(step['capture_path']))
        File.binwrite(step['capture_path'], png)
        capture = {
          'path' => step['capture_path'],
          'width' => 240,
          'height' => 180,
          'bytes' => png.bytesize,
          'sha256' => Digest::SHA256.hexdigest(png),
          'windowID' => 4242,
          'mode' => step['include_menubar'] ? 'menubar_and_window_region' : 'window'
        }
      end

      events << {
        'id' => step['id'],
        'action_id' => step['action_id'],
        'op' => step['op'],
        'status' => 'passed',
        'performed_at' => Time.now.utc.iso8601,
        'duration_ms' => 25,
        'control' => { 'role' => 'AXButton', 'subrole' => '', 'identifier' => Array(step['identifiers']).first.to_s, 'label' => Array(step['labels']).first.to_s, 'enabled' => true },
        'matched_readbacks' => ["observed:#{step['id']}"],
        'observed_window_frame' => { 'x' => 100, 'y' => 100, 'width' => 800, 'height' => 600 },
        'capture' => capture,
        'detail' => "Simulated live AX execution for #{step['id']}"
      }
    end

    restore_events = Array(plan['restore_steps']).map do |step|
      {
        'id' => step['id'],
        'action_id' => step['action_id'],
        'op' => step['op'],
        'status' => 'passed',
        'performed_at' => Time.now.utc.iso8601,
        'duration_ms' => 12,
        'matched_readbacks' => ["restored:#{step['id']}"]
      }
    end

    payload = {
      'status' => 'passed',
      'started_at' => Time.now.utc.iso8601,
      'finished_at' => Time.now.utc.iso8601,
      'host' => 'Stephans-Mac-mini.local',
      'accessibility_trusted' => trusted,
      'process' => {
        'pid' => pid,
        'bundle_id' => 'com.sanesales.app',
        'localized_name' => 'SaneSales',
        'bundle_path' => '/Applications/SaneSales.app',
        'is_active' => true
      },
      'initial_probe' => {
        'window_count' => 1,
        'window_title' => 'SaneSales',
        'window_frame' => { 'x' => 100, 'y' => 100, 'width' => 800, 'height' => 600 },
        'welcome_sheet_visible' => false,
        'sidebar_items' => %w[Dashboard Orders Products Settings],
        'visible_tab_labels' => [],
        'extras_menubar_present' => true
      },
      'events' => events,
      'restore_events' => restore_events
    }
    File.write(result_path, JSON.pretty_generate(payload))
    payload
  end
end

def real_contract_runner(dir)
  harness = ContractHarness.new
  lambda do
    Dir.chdir(dir) do
      report = harness.customer_ui_contract_report(config: { 'name' => 'SaneSales' })
      JSON.parse(JSON.generate(report))
    end
  end
end

exit(run_tests('SaneSales Customer UI Action Sweep') do
  test_category('Driver compilation and plan safety') do
    test('customer_ui_ax_driver.swift compiles and links cleanly and rejects missing args') do
      driver_src = SaneSalesCustomerUIActionSweep::DRIVER_SOURCE_PATH
      assert(File.file?(driver_src), "Missing #{driver_src}")
      Dir.mktmpdir('sales-driver-build-') do |dir|
        bin = File.join(dir, 'sanesales_ax_driver')
        out, status = Open3.capture2e('xcrun', 'swiftc', '-parse-as-library', driver_src, '-o', bin)
        assert(status.success?, "swiftc build failed:\n#{out}")
        assert(File.executable?(bin), 'Expected compiled AX driver binary')
        usage_out, usage_status = Open3.capture2e(bin)
        assert(!usage_status.success?, 'Expected non-zero exit when called without --plan/--output')
        assert_includes(usage_out, 'Usage: customer_ui_ax_driver --plan PLAN.json --output RESULT.json')
      end
      true
    end

    test('Orders range presses require Selected on the exact button in both modes') do
      [false, true].each do |demo|
        plan = SaneSalesCustomerUIActionSweep.new.build_driver_plan(expected_pid: 123, initial_time_range: 'Today', demo_mode: demo)
        ranges = plan[:steps].select { |step| step[:id].start_with?('orders-range-') }
        assert_eq(ranges.map { |step| step[:identifiers].first }, %w[orders.range.thirtyDays orders.range.today])
        ranges.each do |step|
          assert_eq(step[:expected_value], 'Selected')
          assert_eq(step[:expected], [step[:identifiers]])
        end
      end
      true
    end

    test('every SOURCE_GUARDS line still exists in the real source') do
      root = File.expand_path('..', __dir__)
      outdated = SaneSalesCustomerUIActionSweep::SOURCE_GUARDS.flat_map do |id, checks|
        checks.reject { |path, needle| File.file?(File.join(root, path)) && File.read(File.join(root, path)).include?(needle) }
              .map { |path, needle| "#{id}: #{path}: #{needle}" }
      end
      assert_eq([], outdated)
      true
    end

    test('real repo manifest, SOURCE_GUARDS, and driver plan cover all 15 actions cleanly') do
      sweep = SaneSalesCustomerUIActionSweep.new
      manifest = YAML.safe_load(File.read(SaneSalesCustomerUIActionSweep::MANIFEST_PATH), aliases: false)
      action_ids = manifest.fetch('actions').map { |a| a.fetch('id') }
      assert_eq(action_ids.length, 15)
      assert_eq(action_ids.sort, SaneSalesCustomerUIActionSweep::SOURCE_GUARDS.keys.sort)

      # Verify every SOURCE_GUARD needle still matches the real repo.
      sweep.send(:verify_source_guards!, action_ids)

      plan = sweep.build_driver_plan(expected_pid: 9999, initial_time_range: '30D')
      assert(SaneSalesCustomerUIActionSweep.validate_plan_safety!(plan))

      # Every live macOS action must appear in the AX plan (widgets + watch are handled by local proof/snapshot checks).
      non_ax_actions = %w[widgets-ios-macos-lockscreen-actions watch-dashboard-complication-actions]
      planned_actions = plan[:steps].map { |s| s[:action_id] }.uniq
      missing = (action_ids - non_ax_actions) - planned_actions
      assert_eq(missing, [])

      # Restore steps must dismiss overlays, return to Dashboard, and restore 30D.
      restore_ids = plan[:restore_steps].map { |s| s[:id] }
      assert_includes(restore_ids, 'restore-dismiss-overlays')
      assert_includes(restore_ids, 'restore-dashboard-section')
      assert_includes(restore_ids, 'restore-initial-time-range')
      restore_range_step = plan[:restore_steps].find { |s| s[:id] == 'restore-initial-time-range' }
      assert_eq(restore_range_step[:identifiers], ['dashboard.range.thirtyDays'])
      true
    end

    test('validate_plan_safety! blocks unsafe press targets') do
      %w[Disconnect Save Donate Quit Check\ Now Clear\ Cache].each do |danger|
        bad_plan = { steps: [{ id: 'bad', action_id: 'x', op: 'press', labels: [danger] }], restore_steps: [] }
        raised = false
        begin
          SaneSalesCustomerUIActionSweep.validate_plan_safety!(bad_plan)
        rescue RuntimeError => e
          raised = e.message.include?('Unsafe press step blocked')
        end
        assert(raised, "Expected unsafe target #{danger.inspect} to be blocked")
      end
      true
    end

    test('Custom initial time range adds Apply step in restore_steps') do
      sweep = SaneSalesCustomerUIActionSweep.new
      plan = sweep.build_driver_plan(expected_pid: 123, initial_time_range: 'Custom')
      restore_ids = plan[:restore_steps].map { |s| s[:id] }
      assert_includes(restore_ids, 'restore-custom-range-apply')
      true
    end

    test('--plan exits 0 and prints valid JSON without launching app or writing receipts') do
      out, status = Open3.capture2e(RbConfig.ruby, File.join(SaneSalesCustomerUIActionSweep::PROJECT_ROOT, 'scripts', 'customer_ui_action_sweep.rb'), '--plan')
      assert(status.success?, out)
      parsed = JSON.parse(out)
      assert_eq(parsed['app_name'], 'SaneSales')
      assert_eq(parsed['demo_mode'], false)
      assert(parsed['steps'].is_a?(Array) && parsed['steps'].length >= 20)
      assert(parsed['restore_steps'].is_a?(Array) && parsed['restore_steps'].length >= 3)
      true
    end

    test('validate_plan_safety! blocks demo-only steps outside demo mode and unsafe provider menu targets') do
      bad_demo_plan = {
        demo_mode: false,
        steps: [{ id: 'custom-range-applied', action_id: 'dashboard-range-refresh-filter-actions', op: 'apply_custom_range', demo_only: true }],
        restore_steps: []
      }
      msg = begin
        SaneSalesCustomerUIActionSweep.validate_plan_safety!(bad_demo_plan)
        'unexpected pass'
      rescue RuntimeError => e
        e.message
      end
      assert_includes(msg, 'Demo-only step blocked outside demo mode')

      ['Disconnect', 'Connect Stripe'].each do |bad_menu|
        bad_menu_plan = {
          demo_mode: true,
          steps: [{ id: 'bad-menu', action_id: 'x', op: 'select_provider_filter', demo_only: true, menu_item: bad_menu }],
          restore_steps: []
        }
        menu_msg = begin
          SaneSalesCustomerUIActionSweep.validate_plan_safety!(bad_menu_plan)
          'unexpected pass'
        rescue RuntimeError => e
          e.message
        end
        assert_includes(menu_msg, 'Unsafe provider menu target blocked')
      end
      true
    end

    test('a saved preference or a single flag cannot authorize a demo interaction') do
      [[], ['--demo'], ['--sane-no-keychain']].each do |flags|
        sweep = SaneSalesCustomerUIActionSweep.new(process_args_provider: ->(_pid) { flags })
        assert_eq(sweep.send(:demo_mode_active?, 111, { demo_mode: true }), false)
      end
    end

    test('demo_mode plan includes 14 demo-only verified interactions and passes plan safety') do
      sweep = SaneSalesCustomerUIActionSweep.new
      non_demo = sweep.build_driver_plan(expected_pid: 111, initial_time_range: 'Today', demo_mode: false)
      assert_eq(non_demo[:demo_mode], false)
      assert(non_demo[:steps].none? { |s| s[:demo_only] == true })

      demo_plan = sweep.build_driver_plan(expected_pid: 111, initial_time_range: '7D', demo_mode: true)
      assert_eq(demo_plan[:demo_mode], true)
      assert(SaneSalesCustomerUIActionSweep.validate_plan_safety!(demo_plan))

      demo_ids = demo_plan[:steps].select { |s| s[:demo_only] == true }.map { |s| s[:id] }
      expected_demo_ids = %w[
        provider-filter-applied
        provider-filter-cleared
        custom-range-applied
        customer-search-result
        product-search-result
        order-search-result
        provider-filter-result
        order-detail-verified
        chart-selection-confirmed
        lemon-key-entry-verified
        gumroad-key-entry-verified
        stripe-key-entry-verified
        fixture-refresh-complete
        csv-header-verified
      ]
      assert_eq(demo_ids, expected_demo_ids)
      true
    end
  end

  test_category('Host and instance gates') do
    test('fails closed off-Mini') do
      Dir.mktmpdir('sales-off-mini-') do |dir|
        build_isolated_repo(dir)
        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-MacBook-Air.local' },
          pid_provider: -> { [1234] }
        )
        msg = begin
          sweep.run_raising!
          'unexpected pass'
        rescue StandardError => e
          e.message
        end
        assert_includes(msg, 'Mini-only sweep')
        true
      end
    end

    test('fails closed when zero or multiple SaneSales instances are running') do
      assert_includes(SaneSalesCustomerUIActionSweep.instance_count_error([]), 'not running')
      assert_includes(SaneSalesCustomerUIActionSweep.instance_count_error([10, 20]), '2 SaneSales instances running')
      assert_eq(SaneSalesCustomerUIActionSweep.instance_count_error([10]), nil)
      true
    end
  end

  test_category('Observed runtime evidence and shared release contract') do
    test('a successful probe pass cannot claim full workflows') do
      Dir.mktmpdir('sales-contract-pass-') do |dir|
        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')

        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          defaults_reader: -> { { selected_time_range: 'Today', demo_mode: false, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true } },
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: true, omits_customer_pii_fields: true, provider_row_count: 2, recent_row_count: 4, detail: 'Verified zero PII keys' } },
          widget_renderer: lambda do
            File.binwrite(widget_png, make_valid_png(width: 900, height: 340, seed: 77))
            { command: 'ruby scripts/render_widget_visual_proof.rb outputs/customer-ui/widget', exit_status: 0, path: widget_png }
          end,
          driver_runner: stub_driver_runner(pid: 54_321),
          contract_runner: real_contract_runner(dir)
        )

        begin
          sweep.run_raising!
          raise 'Probe-only driver should fail'
        rescue RuntimeError => e
          assert_includes(e.message, 'Missing observed completion for')
        end
        gaps = JSON.parse(File.read(File.join(dir, 'outputs', 'customer-ui', 'sanesales-coverage-gaps.json')))
        assert_includes(gaps['missing_observations']['settings-data-demo-refresh-export-actions'], 'csv-header-verified')
        assert_includes(gaps['missing_observations']['orders-search-filter-detail-actions'], 'provider-filter-result')
        assert_eq(real_contract_runner(dir).call['ok'], false)

        # Verify mini-click transcript has real observed runtime evidence and is NOT declaration-only.
        transcript = JSON.parse(File.read(File.join(dir, 'outputs', 'customer-ui', 'sanesales-mini-click-transcript.json')))
        assert_eq(transcript['pid'], 54_321)
        assert_eq(transcript['accessibility_trusted'], true)
        assert(transcript['events'].length >= 30, 'Expected full observed event log')
        assert(transcript['restore_events'].length >= 3, 'Expected restore events')
        assert_eq(transcript['actions'].length, 15)
        transcript['actions'].each do |row|
          assert_eq(row['status'], 'observed')
          assert(row['observed_event_count'].to_i >= 1, "#{row['id']} missing observed events")
          assert(row['observed_screenshot_sha256'].to_s.match?(/\A[0-9a-f]{64}\z/), "#{row['id']} missing sha256")
        end

        assert(!File.exist?(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))
        assert(!File.exist?(File.join(dir, 'outputs', 'customer_ui_action_receipt.json')))
        true
      end
    end

    test('demo-mode sweep passes only with observed clicks; sub-steps it does not click are labelled, never claimed') do
      Dir.mktmpdir('sales-demo-pass-') do |dir|
        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')

        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          process_args_provider: ->(_pid) { ['/Applications/SaneSales.app/Contents/MacOS/SaneSales', '--demo', '--sane-no-keychain'] },
          defaults_reader: -> { { selected_time_range: 'Today', demo_mode: true, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true } },
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: true, omits_customer_pii_fields: true, detail: 'ok' } },
          widget_renderer: lambda do
            File.binwrite(widget_png, make_valid_png(width: 900, height: 340, seed: 88))
            { command: 'ruby scripts/render_widget_visual_proof.rb outputs/customer-ui/widget', exit_status: 0, path: widget_png }
          end,
          driver_runner: stub_driver_runner(pid: 54_321),
          contract_runner: real_contract_runner(dir)
        )

        sweep.run_raising!
        report = real_contract_runner(dir).call
        assert_eq(report['issues'], [])
        assert_eq(report['ok'], true)

        receipt = JSON.parse(File.read(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))
        results = receipt.fetch('action_results')
        assert_eq(results.keys.length, 15)
        products = results.fetch('products-chart-catalog-actions')
        assert_eq(products['not_live_driven'], %w[catalog-row-opened empty-state-routes-verified])
        assert_eq(products['completion_scope'], 'live_clicks_plus_structured_coverage')
        assert_includes(products['workflow']['steps_completed'], 'chart-selection-confirmed')
        assert(!products['workflow']['steps_completed'].include?('catalog-row-opened'), 'a step not clicked must not be listed as completed')
        orders = results.fetch('orders-search-filter-detail-actions')
        assert_eq(orders['not_live_driven'], [])
        assert_eq(orders['completion_scope'], 'live_clicks_with_readback')
        watch = results.fetch('watch-dashboard-complication-actions')
        assert(watch['workflow']['outcome'].include?('not clicked live: watch-dashboard-launched'), watch['workflow']['outcome'])
        true
      end
    end

    test('regression 17 Dec 2026: the old planned-click transcript fails the release contract; the observed one passes') do
      Dir.mktmpdir('sales-declared-') do |dir|
        harness = ContractHarness.new
        manifest = YAML.safe_load(File.read(SaneSalesCustomerUIActionSweep::MANIFEST_PATH))
        # Exactly what the pre-fix runner wrote: manifest rows copied as if they were clicks.
        old_path = File.join(dir, 'old-planned-transcript.json')
        File.write(old_path, JSON.generate({
          generated_at: Time.now.utc.iso8601, app: 'SaneSales', host: 'Stephans-Mac-mini.local',
          actions: manifest.fetch('actions').map do |a|
            { id: a['id'], surfaces: Array(a['surfaces']), inputs: Array(a['user_inputs']), expected_outputs: Array(a['expected_outputs']) }
          end
        }))
        old_issues = harness.send(:customer_ui_declared_artifact_issues, old_path, label: 'old')
        assert(old_issues.any? { |i| i.include?('declaration-only artifact') }, old_issues.inspect)

        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')
        SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          process_args_provider: ->(_pid) { ['/Applications/SaneSales.app/Contents/MacOS/SaneSales', '--demo', '--sane-no-keychain'] },
          defaults_reader: -> { { selected_time_range: 'Today', demo_mode: true, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true } },
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: true, omits_customer_pii_fields: true, detail: 'ok' } },
          widget_renderer: lambda do
            File.binwrite(widget_png, make_valid_png(width: 900, height: 340, seed: 91))
            { command: 'ruby scripts/render_widget_visual_proof.rb outputs/customer-ui/widget', exit_status: 0, path: widget_png }
          end,
          driver_runner: stub_driver_runner(pid: 54_321),
          contract_runner: real_contract_runner(dir)
        ).run_raising!
        new_path = File.join(dir, 'outputs', 'customer-ui', 'sanesales-mini-click-transcript.json')
        assert_eq(harness.send(:customer_ui_declared_artifact_issues, new_path, label: 'new'), [])
        transcript = JSON.parse(File.read(new_path))
        transcript['events'].each do |ev|
          next unless ev['op'] == 'press' && ev['status'] == 'passed'

          assert(Array(ev['matched_readbacks']).any? { |r| !r.to_s.strip.empty? }, "click #{ev['id']} has no state re-read")
        end
        true
      end
    end

    test('a planned completion click with no readback, or an unmapped full workflow, still fails') do
      manifest = YAML.safe_load(File.read(SaneSalesCustomerUIActionSweep::MANIFEST_PATH))
      actions = manifest.fetch('actions')
      events = SaneSalesCustomerUIActionSweep::COMPLETION_EVENTS.flat_map do |action_id, ids|
        ids.map { |id| { 'id' => id, 'action_id' => action_id, 'status' => 'passed', 'matched_readbacks' => ['seen'] } }
      end
      assert_eq(SaneSalesCustomerUIActionSweep.completion_gaps(actions, events), {})

      blank = events.map { |ev| ev['id'] == 'provider-filter-result' ? ev.merge('matched_readbacks' => ['']) : ev }
      assert_eq(SaneSalesCustomerUIActionSweep.completion_gaps(actions, blank), { 'orders-search-filter-detail-actions' => ['provider-filter-result'] })

      extra = actions + [{ 'id' => 'new-unmapped-workflow', 'required_proof_level' => 'full_runtime_completion' }]
      assert_eq(SaneSalesCustomerUIActionSweep.completion_gaps(extra, events)['new-unmapped-workflow'], ['unmapped-workflow'])
      true
    end

    test('failed AX step fails closed and preserves existing receipts untouched') do
      Dir.mktmpdir('sales-fail-closed-') do |dir|
        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')
        FileUtils.mkdir_p(File.join(dir, '.sane'))
        File.write(File.join(dir, '.sane', 'customer_ui_action_receipt.json'), "prior-receipt-sentinel\n")
        File.write(File.join(dir, 'outputs', 'customer_ui_action_receipt.json'), "prior-receipt-sentinel\n")

        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          defaults_reader: -> { { selected_time_range: 'Today', demo_mode: false, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true } },
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: false, omits_customer_pii_fields: true, detail: 'ok' } },
          widget_renderer: -> { { command: 'render', exit_status: 0, path: widget_png } },
          driver_runner: stub_driver_runner(pid: 54_321, fail_step_id: 'nav-orders'),
          contract_runner: real_contract_runner(dir)
        )

        msg = begin
          sweep.run_raising!
          'unexpected pass'
        rescue StandardError => e
          e.message
        end
        assert_includes(msg, 'Simulated AX failure on nav-orders')
        assert_eq(File.read(File.join(dir, '.sane', 'customer_ui_action_receipt.json')), "prior-receipt-sentinel\n")
        assert_eq(File.read(File.join(dir, 'outputs', 'customer_ui_action_receipt.json')), "prior-receipt-sentinel\n")
        failures = Dir.glob(File.join(dir, 'outputs', 'customer-ui', 'customer-ui-action-sweep-failure-*.json'))
        assert_eq(failures.length, 1)
        true
      end
    end

    test('duplicate screenshot bytes fail closed instead of fabricating unique bytes') do
      Dir.mktmpdir('sales-dup-shots-') do |dir|
        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')

        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          defaults_reader: -> { { selected_time_range: 'Today', demo_mode: false, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true } },
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: false, omits_customer_pii_fields: true, detail: 'ok' } },
          widget_renderer: -> { { command: 'render', exit_status: 0, path: widget_png } },
          driver_runner: stub_driver_runner(pid: 54_321, duplicate_capture: true),
          contract_runner: real_contract_runner(dir)
        )

        msg = begin
          sweep.run_raising!
          'unexpected pass'
        rescue StandardError => e
          e.message
        end
        assert_includes(msg, 'Duplicate screenshot bytes observed')
        assert(!File.exist?(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))
        true
      end
    end

    test('unrestored pre-sweep user defaults fail closed') do
      Dir.mktmpdir('sales-state-drift-') do |dir|
        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')
        reads = 0
        drifting_defaults = lambda do
          reads += 1
          if reads == 1
            { selected_time_range: 'Today', demo_mode: false, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true }
          else
            { selected_time_range: 'All', demo_mode: false, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true }
          end
        end

        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          defaults_reader: drifting_defaults,
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: false, omits_customer_pii_fields: true, detail: 'ok' } },
          widget_renderer: -> { { command: 'render', exit_status: 0, path: widget_png } },
          driver_runner: stub_driver_runner(pid: 54_321),
          contract_runner: real_contract_runner(dir)
        )
        # Avoid 2s sleep in unit test by stubbing wait_for_post_sweep_defaults attempts to 1.
        sweep.define_singleton_method(:wait_for_post_sweep_defaults) { |pre, **| sweep.send(:instance_variable_get, :@defaults_reader).call }

        msg = begin
          sweep.run_raising!
          'unexpected pass'
        rescue StandardError => e
          e.message
        end
        assert_includes(msg, 'Pre-sweep selectedTimeRange was "Today", post-sweep is "All"')
        true
      end
    end

    test('missing Accessibility trust fails closed') do
      Dir.mktmpdir('sales-ax-untrusted-') do |dir|
        build_isolated_repo(dir)
        widget_png = File.join(dir, 'outputs', 'customer-ui', 'widget', 'widget-proof-contact-sheet.png')
        sweep = SaneSalesCustomerUIActionSweep.new(
          project_root: dir,
          host_provider: -> { 'Stephans-Mac-mini.local' },
          pid_provider: -> { [54_321] },
          defaults_reader: -> { { selected_time_range: 'Today', demo_mode: false, show_in_menu_bar: true, show_in_dock: true, has_seen_welcome: true } },
          shared_snapshot_reader: -> { { checked_at: Time.now.utc.iso8601, snapshot_present: false, omits_customer_pii_fields: true, detail: 'ok' } },
          widget_renderer: -> { { command: 'render', exit_status: 0, path: widget_png } },
          driver_runner: stub_driver_runner(pid: 54_321, trusted: false),
          contract_runner: real_contract_runner(dir)
        )
        msg = begin
          sweep.run_raising!
          'unexpected pass'
        rescue StandardError => e
          e.message
        end
        assert_includes(msg, 'Accessibility trust')
        true
      end
    end
  end
end)
