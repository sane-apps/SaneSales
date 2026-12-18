# frozen_string_literal: true
# Ported from SaneLot scripts/release_gate_resource.rb (17 Dec 2026). Launches the app on an iOS
# simulator, runs SaneMaster resource_soak against it, and returns the resource proof that
# SaneProcess appstore_preflight checks (appstore_storefront_receipts.rb).

require 'digest'
require 'json'
require 'open3'
require 'rbconfig'

module SaneSalesReleaseGateResource
  module_function

  RUN_TIMEOUT_SECONDS = 75
  MAX_OUTPUT_BYTES = 65_536
  LAUNCH_WARMUP_SECONDS = 5

  def run(root:, bundle_id:, simulator_udid:, output_dir:, duration_seconds: 30,
          runner: nil, launch_runner: nil, terminate_runner: nil, sleeper: nil)
    prepare_output_directory(output_dir)
    launched_pid = launch_app!(
      root: root, bundle_id: bundle_id, simulator_udid: simulator_udid,
      runner: launch_runner, terminate_runner: terminate_runner
    )
    result = primary_error = cleanup_error = nil
    begin
      (sleeper || Kernel.method(:sleep)).call(LAUNCH_WARMUP_SECONDS)
      artifact_path = File.join(output_dir, 'resource-soak.json')
      log_path = File.join(output_dir, 'resource-soak.log')
      command = sanemaster_command(root) + [
        'resource_soak',
        '--target', 'ios-simulator', '--bundle-id', bundle_id,
        '--simulator-udid', simulator_udid, '--fixed',
        '--duration-seconds', duration_seconds.to_s, '--interval-seconds', '2',
        '--artifact', artifact_path, '--log', log_path
      ]
      output, status = runner ? runner.call(command, root) : bounded_capture(command, root)
      unless status&.success?
        detail = output.to_s.gsub(/\s+/, ' ').strip.slice(0, 240)
        raise "iOS resource check failed#{detail.empty? ? '' : ": #{detail}"}"
      end
      result = validate(
        artifact_path: artifact_path, log_path: log_path,
        bundle_id: bundle_id, simulator_udid: simulator_udid
      )
    rescue StandardError => error
      primary_error = error
    ensure
      begin
        terminate_app!(
          root: root, bundle_id: bundle_id, simulator_udid: simulator_udid,
          expected_pid: launched_pid, runner: terminate_runner
        )
      rescue StandardError => error
        cleanup_error = error
      end
    end

    if primary_error && cleanup_error
      raise RuntimeError,
            "#{primary_error.message}; cleanup also failed: #{cleanup_error.message}",
            primary_error.backtrace
    end
    raise primary_error if primary_error
    raise cleanup_error if cleanup_error

    result
  end

  # SaneSales' scripts/SaneMaster.rb is a bash wrapper (it delegates to SaneProcess), unlike
  # SaneLot's Ruby entry point; running it with ruby fails "no Ruby script found in input".
  def sanemaster_command(root)
    path = File.join(root, 'scripts', 'SaneMaster.rb')
    first_line = File.open(path, &:gets).to_s
    first_line.start_with?('#!') && !first_line.include?('ruby') ? ['/bin/bash', path] : [RbConfig.ruby, path]
  end

  def launch_app!(root:, bundle_id:, simulator_udid:, runner: nil, terminate_runner: nil)
    raise 'invalid iOS resource bundle identifier' unless
      bundle_id.to_s.match?(/\A[A-Za-z0-9.-]+\z/)
    raise 'invalid iOS resource simulator identifier' unless
      simulator_udid.to_s.match?(/\A[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z/)

    command = [
      '/usr/bin/xcrun', 'simctl', 'launch', '--terminate-running-process',
      simulator_udid, bundle_id
    ]
    output, status = runner ? runner.call(command, root) : bounded_capture(command, root)
    match = output.to_s.match(/\A#{Regexp.escape(bundle_id)}:\s+([1-9][0-9]*)\s*\z/)
    return Integer(match[1], 10) if status&.success? && match

    if status&.success?
      begin
        terminate_app!(
          root: root, bundle_id: bundle_id, simulator_udid: simulator_udid,
          expected_pid: nil, runner: terminate_runner
        )
      rescue StandardError => cleanup_error
        detail = output.to_s.gsub(/\s+/, ' ').strip.slice(0, 160)
        raise "iOS resource app launch identity failed#{detail.empty? ? '' : ": #{detail}"}; " \
              "cleanup also failed: #{cleanup_error.message}"
      end
    end

    detail = output.to_s.gsub(/\s+/, ' ').strip.slice(0, 240)
    raise "iOS resource app launch failed#{detail.empty? ? '' : ": #{detail}"}"
  end

  def terminate_app!(root:, bundle_id:, simulator_udid:, expected_pid:, runner: nil)
    command = ['/usr/bin/xcrun', 'simctl', 'terminate', simulator_udid, bundle_id]
    output, status = runner ? runner.call(command, root) : bounded_capture(command, root)
    return true if status&.success?

    detail = output.to_s.gsub(/\s+/, ' ').strip.slice(0, 200)
    identity = expected_pid ? " pid=#{expected_pid}" : ''
    raise "iOS resource app cleanup failed#{identity}#{detail.empty? ? '' : ": #{detail}"}"
  end

  def validate(artifact_path:, log_path:, bundle_id:, simulator_udid:, expected_project: 'SaneSales')
    artifact_raw, artifact_identity = read_private_artifact(artifact_path)
    log_raw, log_identity = read_private_artifact(log_path)
    artifact = JSON.parse(artifact_raw)
    candidate = artifact['candidate'] || {}
    target = artifact['target'] || {}
    source = target['source_binding'] || {}
    issues = Array(artifact['issues'])
    valid = (
      artifact['status'] == 'pass' && artifact['schema_version'] == 2 &&
      artifact['sample_count'].to_i.positive? &&
      artifact['physical_sample_count'] == artifact['sample_count'] &&
      artifact['missing_sample_count'].to_i.zero? && issues.empty? &&
      target['kind'] == 'ios-simulator' && target['ownership'] == 'attached' &&
      target.dig('timeout', 'reached') == true &&
      candidate['bundle_id'] == bundle_id && candidate['simulator_udid'] == simulator_udid &&
      bundle_id.to_s.match?(/\A[A-Za-z0-9.-]+\z/) &&
      simulator_udid.to_s.match?(/\A[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z/) &&
      source['project'].to_s == expected_project &&
      source['fingerprint'].to_s.match?(/\A[0-9a-f]{64}\z/) &&
      target.dig('cleanup', 'result') == 'not_owned'
    )
    raise 'iOS resource receipt is stale, incomplete, or failed' unless valid

    {
      'status' => artifact.fetch('status'),
      'target' => target.fetch('kind'),
      'bundle_id' => bundle_id,
      'simulator_udid' => simulator_udid,
      'source_project' => source.fetch('project'),
      'source_fingerprint' => source.fetch('fingerprint'),
      'sample_count' => artifact.fetch('sample_count'),
      'duration_seconds' => artifact.fetch('duration_seconds'),
      'avg_cpu' => artifact.fetch('avg_cpu'),
      'peak_rss_mb' => artifact.fetch('peak_rss_mb'),
      'peak_physical_footprint_mb' => artifact.fetch('peak_physical_footprint_mb'),
      'peak_fd_count' => artifact.fetch('peak_fd_count'),
      'artifact_path' => artifact_path,
      'artifact_sha256' => Digest::SHA256.hexdigest(artifact_raw),
      'artifact_device' => artifact_identity.fetch(:device),
      'artifact_inode' => artifact_identity.fetch(:inode),
      'log_path' => log_path,
      'log_sha256' => Digest::SHA256.hexdigest(log_raw),
      'log_device' => log_identity.fetch(:device),
      'log_inode' => log_identity.fetch(:inode)
    }
  rescue JSON::ParserError, KeyError => error
    raise "invalid iOS resource receipt: #{error.message}"
  end

  def prepare_output_directory(path)
    parent = File.dirname(path)
    parent_stat = File.lstat(parent)
    raise 'iOS resource output parent is unsafe' unless
      parent_stat.directory? && !parent_stat.symlink? && File.realpath(parent) == File.absolute_path(parent)
    raise 'iOS resource output already exists' if File.exist?(path) || File.symlink?(path)

    Dir.mkdir(path, 0o700)
    File.chmod(0o700, path)
  end

  def read_private_artifact(path)
    expected = File.lstat(path)
    unless expected.file? && !expected.symlink? && expected.nlink == 1 &&
           expected.uid == Process.uid && (expected.mode & 0o777) == 0o600
      raise 'iOS resource artifact is unsafe'
    end
    flags = File::RDONLY | (File.const_defined?(:NOFOLLOW) ? File::NOFOLLOW : 0)
    raw = nil
    File.open(path, flags) do |file|
      opened = file.stat
      raise 'iOS resource artifact changed' unless
        opened.file? && opened.dev == expected.dev && opened.ino == expected.ino
      raw = file.read
    end
    [raw, { device: expected.dev, inode: expected.ino }]
  end

  def bounded_capture(command, root)
    output = +''
    status = nil
    Open3.popen2e(*command, chdir: root, pgroup: true) do |_stdin, stream, thread|
      reader = Thread.new do
        stream.each { |line| output << line if output.bytesize < MAX_OUTPUT_BYTES }
      end
      unless thread.join(RUN_TIMEOUT_SECONDS)
        Process.kill('TERM', -thread.pid)
        thread.join(2)
        Process.kill('KILL', -thread.pid) if thread.alive?
        thread.join
      end
      reader.join(2)
      status = thread.value unless thread.alive?
    rescue Errno::ESRCH
      thread.join
    end
    [output, status]
  end
  private_class_method :prepare_output_directory, :read_private_artifact, :bounded_capture,
                       :launch_app!, :terminate_app!
end
