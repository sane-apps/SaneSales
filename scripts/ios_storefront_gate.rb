#!/usr/bin/env ruby
# frozen_string_literal: true

# iOS App Store storefront proof for SaneSales (ported from SaneLot
# scripts/iphone_storefront_gate.rb, 17 Dec 2026).
#
# SaneProcess appstore_preflight (scripts/sanemaster/appstore_storefront_receipts.rb) refuses an
# iOS submission unless the iPhone and iPad store images are bound to the exact pushed commit,
# with an iOS-simulator resource run of the app and an iPad visual verdict. This tool writes that
# evidence:
#
#   ruby scripts/ios_storefront_gate.rb capture
#     Mini only, through sane-sim-run (see SIM_RUN_HINT), clean and pushed source. Builds the Release-AppStore simulator app through
#     scripts/capture_appstore_screenshots.sh (iPhone + iPad only), checks the five store images
#     per family (fresh, right size, distinct), runs the app on each simulator under
#     SaneMaster resource_soak, then writes 0600 receipts to outputs/storefront/.
#
#   ruby scripts/ios_storefront_gate.rb record-ipad-verdict NOTES.json
#     After a person or agent has looked at every iPad image at original size. NOTES.json:
#     {"inspected_by": "...", "inspected_at_original_size": true,
#      "states": {"01-onboarding": {"verdict": "pass", "note": "..."}, ...}}
#     Every state needs a verdict; any "fail" writes a failed verdict that blocks release.
#
#   ruby scripts/ios_storefront_gate.rb check
#     Re-checks the receipts against the current pushed source (no capture).

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'socket'
require 'time'
require 'yaml'
require_relative 'ios_release_gate_resource'

module SaneSalesIOSStorefront
  module_function

  ROOT = File.expand_path('..', __dir__)
  PROJECT_NAME = 'SaneSales'
  STATE_IDS = %w[01-onboarding 02-dashboard 03-orders 04-products 05-settings].freeze
  FAMILIES = {
    'iphone' => {
      glob_key: 'ios', receipt_key: 'ios_receipt', suffix: '-dark-6.7.png',
      simulator_env: 'IPHONE_NAME', simulator_name: 'iPhone 17 Pro Max', pixels: '1320x2868'
    },
    'ipad' => {
      glob_key: 'ipad', receipt_key: 'ipad_receipt', suffix: '-dark-ipad.png',
      simulator_env: 'IPAD_NAME', simulator_name: 'iPad Pro 13-inch (M5)', pixels: '2064x2752'
    }
  }.freeze
  # Sizes appstore_submit.rb uploads as-is (ACCEPTED_SCREENSHOT_SIZES). 1206x2622 (iPhone 17 Pro) is refused
  # for the APP_IPHONE_67 slot (18 Dec 2026: the iOS 1.3.13 submit stopped there after build 1313 was spent).
  STORE_SLOT_SIZES = { 'iphone' => %w[1290x2796 1320x2868 1260x2736], 'ipad' => %w[2048x2732 2064x2752] }.freeze
  CAPTURE_TIMEOUT_SECONDS = 1800
  SIM_RUN_HINT = 'run capture through sane-sim-run: sane-sim-run --book 45 sanesales-ios-storefront-capture -- ruby scripts/ios_storefront_gate.rb capture'
  BUILT_APP = 'build/ScreenshotDerivedData/Build/Products/Release-AppStore-iphonesimulator/SaneSales.app'

  def screenshots_config(root = ROOT)
    config = YAML.safe_load(File.read(File.join(root, '.saneprocess')), aliases: true) || {}
    value = config.dig('appstore', 'screenshots')
    raise 'missing appstore.screenshots in .saneprocess' unless value.is_a?(Hash)

    value
  end

  def receipt_path(root, config, family)
    File.expand_path(config.fetch(FAMILIES.fetch(family).fetch(:receipt_key)), root)
  end

  def git(root, *args)
    output, status = Open3.capture2e('git', '-C', root, *args)
    raise "git #{args.first} failed: #{output.strip}" unless status.success?

    output
  end

  # Same identity appstore_preflight computes: named branch, clean tree, HEAD equal to live origin.
  def source_binding(root, remote_commit: nil)
    branch = git(root, 'branch', '--show-current').strip
    raise 'detached HEAD: storefront evidence needs a named pushed branch' if branch.empty?

    commit = git(root, 'rev-parse', 'HEAD').strip
    status = git(root, 'status', '--porcelain=v1', '--untracked-files=all', '--ignore-submodules=none')
    if remote_commit.nil?
      remote = git(root, 'ls-remote', '--exit-code', 'origin', "refs/heads/#{branch}")
      remote_commit = remote.lines.map(&:split).find { |row| row[1] == "refs/heads/#{branch}" }&.first.to_s
    end
    manifest = git(root, 'ls-files', '-s')
    {
      'git_commit' => commit, 'git_branch' => branch, 'git_remote' => 'origin',
      'git_remote_ref' => "refs/heads/#{branch}", 'git_remote_commit' => remote_commit,
      'git_upstream_commit' => remote_commit, 'git_pushed' => !commit.empty? && commit == remote_commit,
      'git_dirty' => !status.empty?, 'git_status_sha256' => Digest::SHA256.hexdigest(status),
      'source_manifest_sha256' => Digest::SHA256.hexdigest(manifest)
    }
  end

  def png_dimensions(path)
    data = File.binread(path, 24)
    raise "invalid PNG: #{path}" unless data&.start_with?("\x89PNG\r\n\x1a\n".b) && data.bytesize >= 24

    data.byteslice(16, 8).unpack('N2')
  end

  def relative(root, path)
    real_root = File.realpath(root)
    real = File.realpath(path)
    raise "path escapes project root: #{path}" unless real.start_with?("#{real_root}/")

    real.delete_prefix("#{real_root}/")
  end

  # The store images for one family: exactly the five states, the native size, distinct bytes, and
  # (when captured_after is given) written by this run.
  def family_states(root, config, family, captured_after: nil)
    spec = FAMILIES.fetch(family)
    pattern = config.fetch(spec.fetch(:glob_key))
    files = Dir.glob(File.join(root, pattern)).sort
    by_id = files.to_h { |path| [File.basename(path).delete_prefix('appstore-').delete_suffix(spec[:suffix]), path] }
    missing = STATE_IDS - by_id.keys
    extra = by_id.keys - STATE_IDS
    raise "#{family} store images missing: #{missing.join(', ')}" unless missing.empty?
    raise "#{family} store images not in the plan: #{extra.join(', ')}" unless extra.empty?

    rows = STATE_IDS.map do |id|
      path = by_id.fetch(id)
      raise "#{family} #{id} is a symlink" if File.symlink?(path)

      pixels = png_dimensions(path).join('x')
      raise "#{family} #{id} is #{pixels}, expected #{spec[:pixels]}" unless pixels == spec[:pixels]
      if captured_after && File.mtime(path) < captured_after
        raise "#{family} #{id} was not written by this capture (#{File.mtime(path).utc.iso8601})"
      end

      { 'id' => id, 'path' => relative(root, path), 'pixels' => pixels,
        'sha256' => Digest::SHA256.file(path).hexdigest, 'bytes' => File.size(path) }
    end
    hashes = rows.map { |row| row['sha256'] }
    raise "#{family} store images contain duplicate bytes" unless hashes.uniq.length == hashes.length

    rows
  end

  def write_private_json(path, payload)
    dir = File.dirname(path)
    FileUtils.mkdir_p(dir)
    raise "receipt directory is a symlink: #{dir}" if File.symlink?(dir)
    raise "receipt path is a symlink: #{path}" if File.symlink?(path)

    temporary = "#{path}.tmp-#{Process.pid}"
    File.write(temporary, "#{JSON.pretty_generate(payload)}\n", mode: 'wx', perm: 0o600)
    File.chmod(0o600, temporary)
    File.rename(temporary, path)
    raise "receipt mode is not 0600: #{path}" unless (File.stat(path).mode & 0o777) == 0o600

    path
  end

  def family_receipt(family:, states:, binding:, device:, resource_proof:, app:, frames_opt_out:)
    binding.merge(
      'source' => 'SaneSales.ios_storefront_gate',
      'status' => 'passed',
      'family' => family,
      'host' => Socket.gethostname,
      'app_bundle_id' => app.fetch('bundle_id'),
      'app_version' => app.fetch('version'),
      'app_build' => app.fetch('build'),
      'simulator_name' => device.fetch('name'),
      'simulator_udid' => device.fetch('udid'),
      'simulator_runtime' => device.fetch('runtime'),
      'native_portrait_pixels' => FAMILIES.fetch(family).fetch(:pixels),
      'status_bar' => '9:41',
      'frames_opt_out' => frames_opt_out,
      'state_count' => states.length,
      'states' => states,
      'resource_proof' => resource_proof,
      'completed_at' => Time.now.utc.iso8601(6)
    )
  end

  def write_receipts!(root:, config:, receipts:)
    receipts.each do |family, payload|
      write_private_json(receipt_path(root, config, family), payload)
    end
    ipad = receipts['ipad']
    write_private_json(File.expand_path(config.fetch('ipad_gate_receipt'), root),
                       ipad.merge('source' => 'SaneSales.ios_storefront_gate.ipad_aggregate'))
    # A new aggregate receipt voids any earlier verdict: the images must be looked at again.
    verdict = File.expand_path(config.fetch('ipad_visual_verdict'), root)
    File.rename(verdict, "#{verdict}.superseded-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}") if File.file?(verdict)
  end

  def record_ipad_verdict!(root:, config:, notes:, binding:)
    aggregate_path = File.expand_path(config.fetch('ipad_gate_receipt'), root)
    aggregate = JSON.parse(File.read(aggregate_path))
    raise 'iPad aggregate receipt is not passed' unless aggregate['status'] == 'passed'
    raise 'iPad aggregate receipt is for another commit' unless aggregate['git_commit'] == binding['git_commit']

    states = aggregate.fetch('states')
    current = family_states(root, config, 'ipad')
    raise 'iPad images changed since the receipt was written' unless
      current.map { |row| row['sha256'] } == states.map { |row| row['sha256'] }
    raise 'notes must say the images were inspected at original size' unless notes['inspected_at_original_size'] == true
    raise 'notes need inspected_by' if notes['inspected_by'].to_s.strip.empty?

    per_state = notes['states'].is_a?(Hash) ? notes['states'] : {}
    ids = states.map { |row| row['id'] }
    missing = ids.reject { |id| %w[pass fail].include?(per_state.dig(id, 'verdict')) }
    raise "notes lack a pass/fail verdict for: #{missing.join(', ')}" unless missing.empty?
    raise 'every verdict needs a note saying what was seen' if ids.any? { |id| per_state.dig(id, 'note').to_s.strip.empty? }

    failed = ids.select { |id| per_state.dig(id, 'verdict') == 'fail' }
    payload = {
      'source' => 'SaneSales.ios_storefront_gate.ipad_verdict',
      'status' => failed.empty? ? 'passed' : 'failed',
      'release_clearance' => failed.empty?,
      'inspected_by' => notes['inspected_by'],
      'inspected_at_original_size' => true,
      'inspected_pixels' => FAMILIES.dig('ipad', :pixels),
      'inspected_count' => ids.length,
      'passed_count' => ids.length - failed.length,
      'failed_count' => failed.length,
      'failed_states' => failed,
      'inspected_states' => ids.map { |id| { 'id' => id }.merge(per_state.fetch(id)) },
      'source_binding' => {
        'git_commit' => aggregate['git_commit'],
        'aggregate_receipt_sha256' => Digest::SHA256.file(aggregate_path).hexdigest,
        'source_manifest_sha256' => aggregate['source_manifest_sha256']
      },
      'completed_at' => Time.now.utc.iso8601(6)
    }
    write_private_json(File.expand_path(config.fetch('ipad_visual_verdict'), root), payload)
    payload
  end

  # capture_appstore_screenshots.sh rewrites the tracked Screenshots/.capture_manifest with only the
  # platforms of this run. Keep its text in the receipt and restore the tracked copy (the Mac and watch
  # store images it lists are still there), so the tree stays clean and bound to the pushed commit.
  # Any other change fails.
  MANIFEST = 'Screenshots/.capture_manifest'

  def restore_capture_manifest!(root)
    changed = git(root, 'status', '--porcelain=v1', '--untracked-files=all').lines.map { |line| line[3..].strip }
    raise "capture changed tracked or new files: #{(changed - [MANIFEST]).join(', ')}" unless (changed - [MANIFEST]).empty?
    return nil unless changed.include?(MANIFEST)

    text = File.read(File.join(root, MANIFEST))
    git(root, 'checkout', '--', MANIFEST)
    text
  end

  def simulator(name)
    output, status = Open3.capture2e('xcrun', 'simctl', 'list', 'devices', 'available', '--json')
    raise "simctl list failed: #{output}" unless status.success?

    matches = JSON.parse(output).fetch('devices').flat_map do |runtime, devices|
      Array(devices).select { |device| device['name'] == name }.map { |device| device.merge('runtime' => runtime) }
    end
    raise "need exactly one available simulator named #{name}, found #{matches.length}" unless matches.length == 1

    matches.first
  end

  # mini-sim-guard shuts down every simulator but the youngest when two are booted, even inside a
  # booked job (17 Dec 2026: it stopped the iPhone during its resource run). Before each resource
  # run, leave only that family's simulator booted.
  def focus_simulator!(udid, runner: nil)
    runner ||= lambda do |*args|
      output, status = Open3.capture2e('xcrun', 'simctl', *args)
      raise "simctl #{args.first} failed: #{output.strip}" unless status.success?

      output
    end
    listing = JSON.parse(runner.call('list', 'devices', 'booted', '--json'))
    booted = listing.fetch('devices').values.flatten.map { |device| device['udid'] }
    (booted - [udid]).each { |other| runner.call('shutdown', other) }
    runner.call('boot', udid) unless booted.include?(udid)
    runner.call('bootstatus', udid, '-b')
    booted - [udid]
  end

  def built_app_identity(root)
    plist = File.join(root, BUILT_APP, 'Info.plist')
    read = lambda do |key|
      value, status = Open3.capture2e('/usr/libexec/PlistBuddy', '-c', "Print :#{key}", plist)
      raise "cannot read #{key} from #{plist}" unless status.success?

      value.strip
    end
    { 'bundle_id' => read.call('CFBundleIdentifier'), 'version' => read.call('CFBundleShortVersionString'),
      'build' => read.call('CFBundleVersion') }
  end

  # The iPhone/iPad version only: an iOS fix can ship while the Mac targets keep an older version.
  def project_version(root)
    targets = (YAML.safe_load(File.read(File.join(root, 'project.yml')), aliases: true) || {}).fetch('targets', {})
    versions = targets.values.filter_map do |spec|
      next unless spec['platform'].to_s.downcase == 'ios' && spec['type'].to_s == 'application'

      spec.dig('settings', 'base', 'MARKETING_VERSION')
    end.map(&:to_s).uniq
    raise "iOS app targets in project.yml disagree on MARKETING_VERSION: #{versions.join(', ')}" if versions.length > 1

    versions.first
  end

  def run_capture(root)
    host = Socket.gethostname
    raise "capture runs on the Mac Mini only, not #{host}" unless host.downcase.include?('mini')
    # mini-sim-guard shuts every simulator down when load passes 12 unless a labelled sim job holds
    # the lock (17 Dec 2026: the plain heavy_run capture lost its iPad mid-shot).
    raise SIM_RUN_HINT unless ENV['SANE_SIM_RUN'] == '1'

    config = screenshots_config(root)
    opt_out = config['frames_opt_out'].to_s.strip
    binding = source_binding(root)
    raise 'working tree must be clean before storefront evidence is captured' if binding['git_dirty']
    raise 'HEAD must be pushed to origin before storefront evidence is captured' unless binding['git_pushed']

    stamp = Time.now.utc.strftime('%Y%m%dT%H%M%SZ')
    outputs = File.join(root, 'outputs', 'storefront')
    FileUtils.mkdir_p(outputs)
    log_path = File.join(outputs, "capture-#{stamp}.log")
    started = Time.now - 1
    env = { 'CAPTURE_MAC' => '0', 'CAPTURE_WATCH' => '0', 'CAPTURE_IPHONE' => '1', 'CAPTURE_IPAD' => '1',
            'SYNC_WEBSITE_IMAGES' => '0', 'PRUNE_STALE_SCREENSHOTS' => '0',
            'IPHONE_NAME' => FAMILIES.dig('iphone', :simulator_name), 'IPAD_NAME' => FAMILIES.dig('ipad', :simulator_name) }
    puts "Capturing iPhone and iPad store images (log: #{log_path})..."
    pid = Process.spawn(env, 'bash', File.join(root, 'scripts', 'capture_appstore_screenshots.sh'),
                        chdir: root, out: log_path, err: %i[child out], pgroup: true)
    deadline = Time.now + CAPTURE_TIMEOUT_SECONDS
    status = nil
    until (status = Process.wait2(pid, Process::WNOHANG)&.last) || Time.now > deadline
      sleep 2
    end
    unless status
      Process.kill('TERM', -pid)
      Process.wait(pid)
      raise "screenshot capture timed out after #{CAPTURE_TIMEOUT_SECONDS}s"
    end
    raise "screenshot capture failed (exit #{status.exitstatus}); see #{log_path}" unless status.success?

    run_manifest = restore_capture_manifest!(root)
    app = built_app_identity(root)
    expected_version = project_version(root)
    raise "built app is #{app['version']}, project.yml says #{expected_version}" if
      expected_version && app['version'] != expected_version

    receipts = {}
    FAMILIES.each do |family, spec|
      states = family_states(root, config, family, captured_after: started)
      device = simulator(spec[:simulator_name])
      focus_simulator!(device['udid'])
      puts "Running #{app['bundle_id']} on #{device['name']} under resource_soak..."
      proof = SaneSalesReleaseGateResource.run(
        root: root, bundle_id: app['bundle_id'], simulator_udid: device['udid'],
        output_dir: File.join(outputs, "resource-#{family}-#{stamp}")
      )
      receipts[family] = family_receipt(family: family, states: states, binding: binding, device: device,
                                        resource_proof: proof, app: app, frames_opt_out: opt_out)
                         .merge('capture_manifest' => run_manifest, 'capture_log' => relative(root, log_path))
    end
    raise 'source changed during capture' unless source_binding(root, remote_commit: binding['git_remote_commit']) == binding

    write_receipts!(root: root, config: config, receipts: receipts)
    receipts.each_value do |receipt|
      puts "#{receipt['family']}: #{receipt['state_count']} images on #{receipt['simulator_name']}, " \
           "resource run #{receipt.dig('resource_proof', 'sample_count')} samples, " \
           "peak footprint #{receipt.dig('resource_proof', 'peak_physical_footprint_mb')} MB"
    end
    puts "IOS_STOREFRONT_CAPTURED commit=#{binding['git_commit']} app=#{app['version']} (#{app['build']})"
    puts 'Next: inspect every iPad image at original size, then run record-ipad-verdict NOTES.json'
  end

  def run_check(root)
    config = screenshots_config(root)
    binding = source_binding(root)
    issues = []
    FAMILIES.each_key do |family|
      receipt = JSON.parse(File.read(receipt_path(root, config, family)))
      issues << "#{family} receipt commit #{receipt['git_commit'].to_s[0, 12]} != HEAD" unless receipt['git_commit'] == binding['git_commit']
      current = family_states(root, config, family).map { |row| row['sha256'] }
      issues << "#{family} images changed since capture" unless current == receipt['states'].map { |row| row['sha256'] }
    end
    issues << 'HEAD is not pushed' unless binding['git_pushed']
    issues << 'working tree is dirty' if binding['git_dirty']
    if issues.empty?
      puts "IOS_STOREFRONT_CHECK_PASSED commit=#{binding['git_commit']}"
    else
      issues.each { |issue| warn "IOS_STOREFRONT_CHECK_FAILED: #{issue}" }
      exit 1
    end
  end
end

if $PROGRAM_NAME == __FILE__
  root = SaneSalesIOSStorefront::ROOT
  begin
    case ARGV.first
    when 'capture'
      SaneSalesIOSStorefront.run_capture(root)
    when 'record-ipad-verdict'
      notes_path = ARGV[1] or abort('usage: ios_storefront_gate.rb record-ipad-verdict NOTES.json')
      config = SaneSalesIOSStorefront.screenshots_config(root)
      binding = SaneSalesIOSStorefront.source_binding(root)
      result = SaneSalesIOSStorefront.record_ipad_verdict!(
        root: root, config: config, notes: JSON.parse(File.read(notes_path)), binding: binding
      )
      puts "IPAD_VISUAL_VERDICT=#{result['status']} passed=#{result['passed_count']}/#{result['inspected_count']}"
      exit(result['status'] == 'passed' ? 0 : 1)
    when 'check'
      SaneSalesIOSStorefront.run_check(root)
    else
      puts 'Usage: ruby scripts/ios_storefront_gate.rb capture | record-ipad-verdict NOTES.json | check'
      exit(ARGV.empty? || %w[-h --help].include?(ARGV.first) ? 0 : 2)
    end
  rescue StandardError => error
    warn "IOS_STOREFRONT_GATE_FAILED: #{error.message}"
    exit 1
  end
end
