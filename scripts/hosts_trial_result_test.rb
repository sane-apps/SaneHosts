# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'hosts_trial_result'

class HostsTrialResultTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir('hosts-trial-test')
    @manifest = []
    HostsTrialResult::REQUIRED.each do |state, (method, tags)|
      test = @manifest.find { |t| t['testIdentifier'].include?(method) }
      unless test
        test = { 'testIdentifier' => "SaneHostsUITests/#{method}()", 'attachments' => [] }
        @manifest << test
      end
      ["trial-host-#{state}", *tags].each do |tag|
        content = tag.start_with?('trial-host-') ? "com.mrsane.SaneHosts.UITestHost hash revision #{state}" : tag
        File.write(File.join(@dir, tag), content)
        test['attachments'] << { 'exportedFileName' => tag, 'suggestedHumanReadableName' => tag + '_0_uuid',
                                 'timestamp' => Time.now.to_f, 'isAssociatedWithFailure' => false }
      end
    end
  end

  def teardown
    system('trash', @dir, exception: true)
  end

  def verify(hash = 'hash', revision = 'revision')
    HostsTrialResult.validate!(@manifest, @dir, hash, revision, Time.now.to_f - 60) { |image| assert File.size?(image) }
  end

  def test_verified_cases
    assert_equal %w[welcome activeTrial lastDay expired], verify.keys
    assert_raises(RuntimeError) { verify('wrong') }
    assert_raises(RuntimeError) { verify('hash', 'stale') }
  end

  def test_missing_or_repeated_images
    File.write(File.join(@dir, 'trial-last-day'), 'trial-active')
    assert_raises(RuntimeError) { verify }
    @manifest.last.fetch('attachments').clear
    assert_raises(RuntimeError) { verify }
  end

  def test_stale_or_failed_capture
    item = @manifest.first.fetch('attachments').last
    item['timestamp'] = 1
    assert_raises(RuntimeError) { verify }
    item['timestamp'] = Time.now.to_f
    item['isAssociatedWithFailure'] = true
    assert_raises(RuntimeError) { verify }
  end
end
