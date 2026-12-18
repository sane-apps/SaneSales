#!/usr/bin/env ruby
# frozen_string_literal: true

# Run: ruby scripts/ios_storefront_gate_test.rb
#
# Proves the receipts scripts/ios_storefront_gate.rb writes are the ones SaneProcess
# appstore_preflight accepts (scripts/sanemaster/appstore_storefront_receipts.rb), using a
# throwaway git repo pushed to a local bare remote, fixture PNGs at store size and a fixture
# resource-soak artifact. Without the gate (17 Dec 2026) SaneSales had no way to write them and
# the iOS 1.3.13 submission was blocked.

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'yaml'
require 'zlib'
require_relative 'ios_storefront_gate'

SANEPROCESS_RECEIPTS = File.expand_path('~/SaneApps/infra/SaneProcess/scripts/sanemaster/appstore_storefront_receipts.rb')
require SANEPROCESS_RECEIPTS if File.file?(SANEPROCESS_RECEIPTS)

class IOSStorefrontGateTest < Minitest::Test
  Gate = SaneSalesIOSStorefront
  UDIDS = { 'iphone' => '11111111-2222-3333-4444-555555555555', 'ipad' => '66666666-7777-8888-9999-AAAAAAAAAAAA' }.freeze
  CONFIG = {
    'ios' => 'Screenshots/appstore-*-dark-6.7.png', 'ios_receipt' => 'outputs/storefront/iphone-receipt.json',
    'ipad' => 'Screenshots/appstore-*-dark-ipad.png', 'ipad_receipt' => 'outputs/storefront/ipad-receipt.json',
    'ipad_gate_receipt' => 'outputs/storefront/ipad-release-receipt.json',
    'ipad_visual_verdict' => 'outputs/storefront/ipad-visual-verdict.json',
    'frames_opt_out' => 'Privacy-only update; store images unchanged in content.'
  }.freeze

  class Validator
    include SaneMasterModules::AppStoreStorefrontReceipts if defined?(SaneMasterModules::AppStoreStorefrontReceipts)
  end

  def test_project_version_reads_the_ios_app_not_the_mac_app
    app = ->(platform, version) { { 'type' => 'application', 'platform' => platform, 'settings' => { 'base' => { 'MARKETING_VERSION' => version } } } }
    File.write(File.join(@root, 'project.yml'), { 'targets' => { 'Mac' => app.call('macOS', '1.3.13'), 'Phone' => app.call('iOS', '1.3.14') } }.to_yaml)
    assert_equal '1.3.14', Gate.project_version(@root)
  end

  def setup
    @tmp = Dir.mktmpdir('ios-storefront-gate-test-')
    @root = File.join(@tmp, 'SaneSales')
    remote = File.join(@tmp, 'remote.git')
    sh('git', 'init', '-q', '--bare', remote)
    FileUtils.mkdir_p(@root)
    sh('git', 'init', '-q', '-b', 'release/test', @root)
    File.write(File.join(@root, '.gitignore'), "outputs/\nScreenshots/\n")
    File.write(File.join(@root, '.saneprocess'), { 'appstore' => { 'screenshots' => CONFIG } }.to_yaml)
    File.write(File.join(@root, 'README.md'), "fixture\n")
    sh('git', '-C', @root, 'add', '.')
    sh('git', '-C', @root, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-q', '-m', 'fixture')
    sh('git', '-C', @root, 'remote', 'add', 'origin', remote)
    sh('git', '-C', @root, 'push', '-q', 'origin', 'release/test')
    FileUtils.mkdir_p(File.join(@root, 'Screenshots'))
    Gate::FAMILIES.each_with_index do |(family, spec), family_index|
      width, height = spec[:pixels].split('x').map(&:to_i)
      Gate::STATE_IDS.each_with_index do |id, index|
        write_png(File.join(@root, 'Screenshots', "appstore-#{id}#{spec[:suffix]}"), width, height,
                  [index * 40, family_index * 90, 30, 255])
      end
      _ = family
    end
  end

  def teardown
    FileUtils.remove_entry(@tmp) if @tmp && File.directory?(@tmp)
  end

  def sh(*command)
    output, status = Open3.capture2e(*command)
    raise "#{command.join(' ')} failed: #{output}" unless status.success?

    output
  end

  def write_png(path, width, height, rgba)
    chunk = lambda do |type, data|
      [data.bytesize].pack('N') + type.b + data.b + [Zlib.crc32(type.b + data.b)].pack('N')
    end
    row = "\0".b + rgba.pack('C4') * width
    File.binwrite(path, "\x89PNG\r\n\x1a\n".b + chunk.call('IHDR', [width, height, 8, 6, 0, 0, 0].pack('N2C5')) +
      chunk.call('IDAT', Zlib::Deflate.deflate(row * height, 1)) + chunk.call('IEND', ''.b))
  end

  def fixture_resource_proof(family)
    dir = File.join(@root, 'outputs', 'storefront', "resource-#{family}")
    FileUtils.mkdir_p(dir)
    artifact = {
      'status' => 'pass', 'schema_version' => 2, 'sample_count' => 15, 'physical_sample_count' => 15,
      'missing_sample_count' => 0, 'issues' => [], 'duration_seconds' => 30.0, 'avg_cpu' => 0.4,
      'peak_rss_mb' => 120.0, 'peak_physical_footprint_mb' => 40.0, 'peak_fd_count' => 40,
      'candidate' => { 'bundle_id' => 'com.sanesales.app', 'simulator_udid' => UDIDS.fetch(family) },
      'target' => { 'kind' => 'ios-simulator', 'ownership' => 'attached', 'timeout' => { 'reached' => true },
                    'cleanup' => { 'result' => 'not_owned' },
                    'source_binding' => { 'project' => 'SaneSales', 'fingerprint' => 'a' * 64 } }
    }
    artifact_path = File.join(dir, 'resource-soak.json')
    log_path = File.join(dir, 'resource-soak.log')
    File.write(artifact_path, JSON.generate(artifact), perm: 0o600)
    File.write(log_path, "resource soak fixture\n", perm: 0o600)
    SaneSalesReleaseGateResource.validate(artifact_path: artifact_path, log_path: log_path,
                                          bundle_id: 'com.sanesales.app', simulator_udid: UDIDS.fetch(family))
  end

  def write_fixture_receipts(config = CONFIG)
    binding = Gate.source_binding(@root)
    receipts = Gate::FAMILIES.keys.to_h do |family|
      device = { 'name' => Gate::FAMILIES.dig(family, :simulator_name), 'udid' => UDIDS.fetch(family),
                 'runtime' => 'com.apple.CoreSimulator.SimRuntime.iOS-27-2' }
      [family, Gate.family_receipt(
        family: family, states: Gate.family_states(@root, config, family), binding: binding, device: device,
        resource_proof: fixture_resource_proof(family),
        app: { 'bundle_id' => 'com.sanesales.app', 'version' => '1.3.13', 'build' => '1314' },
        frames_opt_out: config['frames_opt_out'].to_s
      )]
    end
    Gate.write_receipts!(root: @root, config: config, receipts: receipts)
    binding
  end

  def passing_notes
    { 'inspected_by' => 'test', 'inspected_at_original_size' => true,
      'states' => Gate::STATE_IDS.to_h { |id| [id, { 'verdict' => 'pass', 'note' => "#{id} looks right" }] } }
  end

  def report(config = CONFIG)
    binding = Gate.source_binding(@root)
    identity = { clean: !binding['git_dirty'], pushed: binding['git_pushed'], commit: binding['git_commit'],
                 branch: binding['git_branch'] }
    Validator.new.send(:appstore_storefront_receipt_report, root: @root, screenshots_config: config,
                                                            source_identity: identity, ios_supports_ipad: true)
  end

  def require_validator
    skip 'SaneProcess appstore_storefront_receipts.rb not on this machine' unless
      defined?(SaneMasterModules::AppStoreStorefrontReceipts)
  end

  def test_receipts_from_the_gate_pass_appstore_preflight
    require_validator
    binding = write_fixture_receipts
    Gate.record_ipad_verdict!(root: @root, config: CONFIG, notes: passing_notes, binding: binding)
    result = report
    assert result[:ok], result[:issues].join("\n")
    assert_equal 2, result[:family_count]
    %w[iphone-receipt.json ipad-receipt.json ipad-release-receipt.json ipad-visual-verdict.json].each do |name|
      assert_equal 0o600, File.stat(File.join(@root, 'outputs', 'storefront', name)).mode & 0o777, name
    end
  end

  def test_preflight_blocks_without_the_ipad_verdict
    require_validator
    write_fixture_receipts
    result = report
    refute result[:ok]
    assert(result[:issues].any? { |issue| issue.include?('ipad visual verdict') }, result[:issues].join("\n"))
  end

  def test_preflight_blocks_bare_images_without_a_written_opt_out_reason
    require_validator
    config = CONFIG.reject { |key, _| key == 'frames_opt_out' }
    binding = write_fixture_receipts(config)
    Gate.record_ipad_verdict!(root: @root, config: config, notes: passing_notes, binding: binding)
    result = report(config)
    refute result[:ok]
    assert(result[:issues].any? { |issue| issue.include?('lack a headline frame') }, result[:issues].join("\n"))
  end

  def test_image_changed_after_capture_is_refused
    require_validator
    binding = write_fixture_receipts
    Gate.record_ipad_verdict!(root: @root, config: CONFIG, notes: passing_notes, binding: binding)
    write_png(File.join(@root, 'Screenshots', 'appstore-02-dashboard-dark-6.7.png'), 1320, 2868, [1, 2, 3, 255])
    result = report
    refute result[:ok]
    assert(result[:issues].any? { |issue| issue.include?('hash does not match') }, result[:issues].join("\n"))
  end

  def test_verdict_needs_a_note_for_every_state_and_a_fail_blocks_release
    binding = write_fixture_receipts
    notes = passing_notes
    notes['states'].delete('05-settings')
    error = assert_raises(RuntimeError) { Gate.record_ipad_verdict!(root: @root, config: CONFIG, notes: notes, binding: binding) }
    assert_includes error.message, '05-settings'
    notes = passing_notes
    notes['states']['03-orders'] = { 'verdict' => 'fail', 'note' => 'clipped header' }
    result = Gate.record_ipad_verdict!(root: @root, config: CONFIG, notes: notes, binding: binding)
    assert_equal 'failed', result['status']
    assert_equal false, result['release_clearance']
    assert_equal ['03-orders'], result['failed_states']
  end

  def test_store_image_set_must_be_complete_sized_distinct_and_fresh
    path = File.join(@root, 'Screenshots', 'appstore-04-products-dark-ipad.png')
    assert_raises(RuntimeError) { Gate.family_states(@root, CONFIG, 'ipad', captured_after: Time.now + 60) }
    File.rename(path, "#{path}.moved")
    assert_match(/missing: 04-products/, assert_raises(RuntimeError) { Gate.family_states(@root, CONFIG, 'ipad') }.message)
    write_png(path, 2048, 2732, [9, 9, 9, 255])
    assert_match(/2048x2732/, assert_raises(RuntimeError) { Gate.family_states(@root, CONFIG, 'ipad') }.message)
    FileUtils.cp(File.join(@root, 'Screenshots', 'appstore-01-onboarding-dark-ipad.png'), path)
    assert_match(/duplicate/, assert_raises(RuntimeError) { Gate.family_states(@root, CONFIG, 'ipad') }.message)
  end

  def test_resource_run_calls_the_sanemaster_wrapper_with_its_own_interpreter
    command = SaneSalesReleaseGateResource.sanemaster_command(Gate::ROOT)
    assert_equal ['/bin/bash', File.join(Gate::ROOT, 'scripts', 'SaneMaster.rb')], command
    ruby_root = File.join(@tmp, 'ruby-entry')
    FileUtils.mkdir_p(File.join(ruby_root, 'scripts'))
    File.write(File.join(ruby_root, 'scripts', 'SaneMaster.rb'), "#!/usr/bin/env ruby\nputs 1\n")
    assert_equal RbConfig.ruby, SaneSalesReleaseGateResource.sanemaster_command(ruby_root).first
  end

  def test_capture_refuses_to_run_outside_a_booked_simulator_job
    previous = ENV.delete('SANE_SIM_RUN')
    skip 'not on the Mini' unless Socket.gethostname.downcase.include?('mini')
    error = assert_raises(RuntimeError) { Gate.run_capture(@root) }
    assert_includes error.message, 'sane-sim-run'
  ensure
    ENV['SANE_SIM_RUN'] = previous if previous
  end

  def test_capture_manifest_is_restored_and_other_changes_refused
    manifest = File.join(@root, 'Screenshots', '.capture_manifest')
    File.write(manifest, "platforms=iphone,ipad,mac\n")
    sh('git', '-C', @root, 'add', '-f', 'Screenshots/.capture_manifest')
    sh('git', '-C', @root, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-q', '-m', 'manifest')
    assert_nil Gate.restore_capture_manifest!(@root)
    File.write(manifest, "platforms=iphone,ipad\n")
    assert_equal "platforms=iphone,ipad\n", Gate.restore_capture_manifest!(@root)
    assert_equal "platforms=iphone,ipad,mac\n", File.read(manifest)
    assert_empty sh('git', '-C', @root, 'status', '--porcelain')
    File.write(File.join(@root, 'README.md'), "changed\n")
    assert_match(/README.md/, assert_raises(RuntimeError) { Gate.restore_capture_manifest!(@root) }.message)
  end

  def test_only_the_target_simulator_stays_booted_for_the_resource_run
    calls = []
    booted = %w[PHONE PAD]
    runner = lambda do |*args|
      calls << args
      args.first == 'list' ? JSON.generate('devices' => { 'iOS-27-3' => booted.map { |udid| { 'udid' => udid } } }) : ''
    end
    assert_equal ['PAD'], Gate.focus_simulator!('PHONE', runner: runner)
    assert_equal [%w[shutdown PAD], %w[bootstatus PHONE -b]], calls.drop(1)
    calls.clear
    booted = []
    Gate.focus_simulator!('PHONE', runner: runner)
    assert_equal [%w[boot PHONE], %w[bootstatus PHONE -b]], calls.drop(1)
  end

  def test_capture_script_shuts_the_iphone_down_before_the_ipad_boots
    script = File.read(File.join(Gate::ROOT, 'scripts', 'capture_appstore_screenshots.sh'))
    iphone_done = script.index('captured_platforms+=("iphone")')
    ipad_boot = script.index('boot_device "${IPAD_UDID}"')
    shutdown = script.index('xcrun simctl shutdown "${IPHONE_UDID}"', iphone_done)
    assert shutdown && shutdown < ipad_boot, 'iPhone simulator must be shut down before the iPad boots'
  end

  def test_captured_sizes_are_ones_the_store_slot_takes_as_is
    Gate::FAMILIES.each do |family, spec|
      assert_includes Gate::STORE_SLOT_SIZES.fetch(family), spec[:pixels], "#{family} capture size"
    end
  end

  def test_project_saneprocess_is_wired_for_the_gate
    config = Gate.screenshots_config(Gate::ROOT)
    %w[ios ios_receipt ipad ipad_receipt ipad_gate_receipt ipad_visual_verdict].each do |key|
      refute config[key].to_s.empty?, "appstore.screenshots.#{key} missing"
    end
    Gate::FAMILIES.each_value do |spec|
      assert config.fetch(spec[:glob_key]).end_with?("*#{spec[:suffix]}"), spec[:glob_key]
    end
    refute config['frames_opt_out'].to_s.strip.empty?,
           'store images carry no headline frame, so .saneprocess must give a written frames_opt_out reason'
  end
end
