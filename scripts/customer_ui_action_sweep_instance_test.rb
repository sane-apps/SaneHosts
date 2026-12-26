#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require_relative "customer_ui_action_sweep"

class SaneHostsSweepInstanceTest < Minitest::Test
  def test_none_or_the_launched_app_is_fine
    assert_nil SaneHostsCustomerUIActionSweep.competing_instance_error(0)
    assert_nil SaneHostsCustomerUIActionSweep.competing_instance_error(1)
  end

  def test_duplicate_instances_are_refused
    assert_match(/2 SaneHosts instances running/, SaneHostsCustomerUIActionSweep.competing_instance_error(2))
  end

  def setup
    @sweep = SaneHostsCustomerUIActionSweep.new
  end

  def test_observed_end_state_required
    [nil, '', "  "].each do |value|
      assert_raises(RuntimeError) { @sweep.send(:observed_text, value, []) }
    end
    assert_equal "3 entries", @sweep.send(:observed_text, "3 entries", [])
  end

  def test_copied_manifest_is_not_evidence
    expected = @sweep.send(:read_manifest).fetch('actions').first.fetch('expected_outputs').first
    [expected, "Observed " + expected.upcase.gsub(' ', '   ')].each do |value|
      assert_raises(RuntimeError) { @sweep.send(:observed_text, value, [expected.downcase.split.join(' ')]) }
    end
  end

  def test_november_portfolio_and_prebuild_captures_are_rejected
    require 'tempfile'
    root = SaneHostsCustomerUIActionSweep::OUTPUT_DIR
    FileUtils.mkdir_p(root)
    Tempfile.create('build', root) do |build|
      %w[portfolio-20261112 new].each do |prefix|
        Tempfile.create([prefix, '.png'], root) do |file|
          file.write('sample')
          file.flush
          File.utime(Time.now - 60, Time.now - 60, file.path) if prefix == 'new'
          error = assert_raises(RuntimeError) { @sweep.send(:observed_file, file.path, build.path) }
          assert_match(prefix == 'new' ? /stale/ : /November/, error.message)
        end
      end
    end
  end

  def test_wrong_binary_cannot_supply_proof
    require 'tempfile'
    root = SaneHostsCustomerUIActionSweep::OUTPUT_DIR
    FileUtils.mkdir_p(root)
    @sweep.instance_variable_set(:@actions, [{ 'id' => 'test' }])
    Tempfile.create(['wrong-build', '.json'], root) do |file|
      file.write(JSON.generate('test' => { 'build_sha256' => 'wrong' }))
      file.flush
      error = assert_raises(RuntimeError) { @sweep.send(:load_observations!, file.path) }
      assert_match(/build mismatch/, error.message)
    end
  end

  def test_revoked_digest_is_rejected_without_original_folder
    error = assert_raises(RuntimeError) do
      @sweep.send(:check_capture!, 'renamed', '58c275fb25cdd4783c7cb8dc435628926a48239a05952c2f2fcc1b1521007946', [])
    end
    assert_match(/reused/, error.message)
  end

  def test_qa_never_counts_as_release
    trial = { 'configuration' => SaneHostsCustomerUIActionSweep::TRIAL_LABEL,
              'fixture_flag' => 'DEBUG', 'action_id' => 'quick-actions-and-paid-access-gates',
              'commit' => `git rev-parse HEAD`.strip, 'build_sha256' => 'f' * 64 }
    @sweep.send(:verify_configuration!, trial, 'a' * 64, qa: true)
    assert_raises(RuntimeError) { @sweep.send(:verify_configuration!, trial, 'a' * 64) }
    assert_raises(RuntimeError) { @sweep.send(:verify_configuration!, trial.merge('configuration' => 'Release'), 'a' * 64) }
    assert_raises(RuntimeError) { @sweep.send(:verify_configuration!, trial, 'f' * 64, qa: true) }
    assert_raises(RuntimeError) { @sweep.send(:verify_configuration!, trial.merge('action_id' => 'profile-lifecycle-actions'), 'a' * 64, qa: true) }
  end

  def test_repeated_or_misordered_observations
    step = { 'step' => 1, 'before' => 'no profile', 'action' => 'press Create', 'after' => 'QA visible' }
    steps = [step, step.merge('step' => 2)]
    assert_raises(RuntimeError) { @sweep.send(:check_steps!, 'id', steps, steps, []) }
    assert_raises(RuntimeError) { @sweep.send(:check_steps!, 'id', steps, steps.reverse, []) }
    same = [step.merge('after' => ' NO  PROFILE ')]
    assert_raises(RuntimeError) { @sweep.send(:check_steps!, 'id', same, same, []) }
  end
end
