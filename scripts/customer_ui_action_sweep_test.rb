#!/usr/bin/env ruby
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative 'customer_ui_action_sweep'

# Test the actual importer without writing either ship receipt.
class SaneHostsExecutionEvidenceValidatorTest < Minitest::Test
  Sweep = SaneHostsCustomerUIActionSweep

  def setup
    @sweep = Sweep.new
    @id = 'profile-lifecycle-actions'
    @build = 'a' * 64
    @image = 'b' * 64
    @event = { 'step' => 1, 'before' => 'Empty list', 'action' => 'press Create', 'after' => 'QA Active, 0 entries' }
    @session = {
      'configuration' => 'Release', 'commit' => `git rev-parse HEAD`.strip, 'scope' => 'isolated fixture',
      'action_id' => @id, 'build_sha256' => @build, 'screenshot_sha256' => @image,
      'pid' => 423, 'hosts_before' => 'c' * 64, 'hosts_after' => 'c' * 64, 'hosts_unchanged' => true
    }
  end

  def with_session
    Dir.mktmpdir('sanehosts-evidence-', Sweep::OUTPUT_DIR) do |dir|
      log = File.join(dir, 'app.log')
      File.write(log, 'SaneHosts[423:abc] launched')
      fixture = File.join(dir, 'fixture.json')
      File.write(fixture, JSON.generate(action_id: @id, status: 'established', initial: { profiles: [] }, final: { profiles: ['QA'] }))
      @session.merge!('fixture' => fixture, 'fixture_sha256' => Digest::SHA256.file(fixture).hexdigest,
                      'app_log_sha256' => Digest::SHA256.file(log).hexdigest)
      yield log, fixture
    end
  end

  def verify(log)
    @sweep.send(:verify_configuration!, @session, @build)
    @sweep.send(:verify_session!, @session, @id, @build, @image, log)
  end

  def test_accepts_fresh_complete_executed_evidence
    with_session { |log, fixture| assert_equal fixture, File.expand_path(verify(log)) }
    @sweep.send(:check_steps!, @id, [@event], [@event], [])
  end

  def test_rejects_synthetic_completed_step_claim
    assert_raises(RuntimeError) { @sweep.send(:check_steps!, @id, [@event], [@event.merge('after' => 'Click Create')], []) }
  end

  def test_rejects_click_receipt_without_real_clicks
    assert_raises(RuntimeError) { @sweep.send(:check_steps!, @id, [@event], [], []) }
    assert_raises(RuntimeError) { @sweep.send(:check_steps!, @id, [], [], []) }
  end

  def test_rejects_wrong_or_missing_action
    with_session do |log, _|
      @session['action_id'] = 'different'
      assert_raises(RuntimeError) { verify(log) }
      @session.delete('action_id')
      assert_raises(KeyError) { verify(log) }
    end
  end

  def test_rejects_click_receipt_bound_to_another_screenshot
    with_session do |log, _|
      @session['screenshot_sha256'] = 'd' * 64
      assert_raises(RuntimeError) { verify(log) }
    end
  end

  def test_rejects_reused_screenshot
    @sweep.send(:check_capture!, @id, @image, [])
    assert_raises(RuntimeError) { @sweep.send(:check_capture!, 'another', @image, []) }
  end

  def test_rejects_stale_source_binding
    @session['commit'] = 'different-source'
    assert_raises(RuntimeError) { @sweep.send(:verify_configuration!, @session, @build) }
  end

  def test_requires_matching_sane_test_session
    now = Time.now
    receipt = { 'app' => 'SaneHosts', 'app_pids' => [423], 'log_path' => 'live.log',
                'state' => 'stopped', 'stop_reason' => 'app_exited',
                'launch_confirmed_at' => (now - 10).iso8601, 'stopped_at' => (now + 10).iso8601 }
    @sweep.send(:validate_capture_time!, receipt, 'live.log', 423, now)
    [[424, now], [423, now - 20], [423, now + 20]].each do |pid, time|
      assert_raises(RuntimeError) { @sweep.send(:validate_capture_time!, receipt, 'live.log', pid, time) }
    end
  end

  def test_trial_state_comes_from_ui
    record = { 'events' => [@event] }
    assert_raises(RuntimeError) { @sweep.send(:trial_state!, record) }
    @event['after'] = 'AXButton 10 days left in trial'
    assert_equal :active, @sweep.send(:trial_state!, record)
    @event['after'] = 'AXStaticText Your 14-day trial has ended'
    assert_equal :expired, @sweep.send(:trial_state!, record)
  end

  def test_rejects_missing_safe_boundary_or_changed_hosts
    with_session do |log, _|
      @session.delete('hosts_unchanged')
      assert_raises(KeyError) { verify(log) }
      @session.merge!('hosts_unchanged' => true, 'hosts_after' => 'd' * 64)
      assert_raises(RuntimeError) { verify(log) }
    end
  end

  def test_rejects_another_process_and_empty_fixture
    with_session do |log, fixture|
      @session['pid'] = 999
      assert_raises(RuntimeError) { verify(log) }
      @session['pid'] = 423
      File.write(fixture, '{}')
      @session['fixture_sha256'] = Digest::SHA256.file(fixture).hexdigest
      assert_raises(RuntimeError) { verify(log) }
    end
  end

  def test_runner_requires_external_execution_evidence
    assert_raises(OptionParser::MissingArgument) { Sweep.execution_path([]) }
  end

  def test_command_line_passes_argv_to_the_runner
    script = File.expand_path('customer_ui_action_sweep.rb', __dir__)
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, script, '--help')
    assert status.success?, stderr
    assert_includes stdout, '--execution-evidence PATH'
    assert_equal 'results.json', Sweep.execution_path(%w[--execution-evidence results.json])
  end
end
