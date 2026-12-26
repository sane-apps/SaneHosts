# frozen_string_literal: true

require 'digest'
require 'json'
require 'open3'
require 'tmpdir'

# Re-export from the native test result. An exported PNG on its own is insufficient.
class HostsTrialResult
  REQUIRED = {
    'welcome' => ['testOnboardingAndTutorial', %w[welcome-7 welcome-completed tutorial-first tutorial-second]],
    'activeTrial' => ['testTrialToolsAndLastDay', %w[trial-active trial-new trial-import trial-template trial-merge trial-family]],
    'lastDay' => ['testTrialToolsAndLastDay', %w[trial-last-day]],
    'expired' => ['testAccessBoundaries', %w[expired-gate license-entry-empty]]
  }.freeze

  def self.read!(path, host, root, release)
    result = File.realpath(path)
    verify = File.realpath(File.join(root, 'outputs/verify'))
    raise 'Unexpected UI result' unless result.start_with?(verify + '/') && result.end_with?('.xcresult')
    binary = File.realpath(host)
    raise 'Missing UI test host' unless binary.start_with?(File.realpath(File.join(root, 'outputs/customer-ui')) + '/') &&
                                       binary.end_with?('/SaneHosts.app/Contents/MacOS/SaneHosts')
    sha = Digest::SHA256.file(binary).hexdigest
    raise 'Expected a separate QA host' if sha == Digest::SHA256.file(release).hexdigest
    library = Digest::SHA256.file(File.join(File.dirname(binary), 'SaneHosts.debug.dylib')).hexdigest
    run = JSON.parse(File.read(File.join(File.dirname(result), 'trial-run.json')))
    raise 'Stale native UI run' unless run.fetch('commit') == `git rev-parse HEAD`.strip &&
                                       run.fetch('result') == result && run.fetch('receipt').match?(/\A[a-f0-9]{32}\z/)
    summary = JSON.parse(run!('get', 'test-results', 'summary', '--path', result))
    raise 'Unsuccessful UI run' unless summary['result'] == 'Passed' && summary['failedTests'] == 0
    folder = Dir.mktmpdir('sanehosts-ui-', File.join(root, 'outputs/customer-ui'))
    run!('export', 'attachments', '--path', result, '--output-path', folder)
    manifest = JSON.parse(File.read(File.join(folder, 'manifest.json')))
    validate!(manifest, folder, sha, library, [File.mtime(release).to_f, run.fetch('started')].max, run.fetch('finished')) { |image| yield image }
      .transform_values { |proof| proof.merge(commit: run.fetch('commit'), receipt: run.fetch('receipt')) }
  end

  def self.run!(*args)
    output, status = Open3.capture2e('xcrun', 'xcresulttool', *args)
    raise 'Cannot read UI test result' unless status.success?
    output
  end

  def self.validate!(manifest, folder, sha, library, earliest, latest = Time.now.to_f)
    seen = {}
    REQUIRED.to_h do |scenario, (method, tags)|
      test = manifest.find { |t| t['testIdentifier'] == "SaneHostsUITests/#{method}()" }
      raise "Missing #{method}" unless test
      attachment = lambda do |tag|
        rows = test.fetch('attachments').select { |a| a.fetch('suggestedHumanReadableName').start_with?(tag + '_') }
        raise "Expected one #{tag}" unless rows.one?
        item = rows.first
        raise "Invalid #{tag}" unless item['isAssociatedWithFailure'] == false && item.fetch('timestamp').between?(earliest, latest)
        path = File.realpath(File.join(folder, item.fetch('exportedFileName')))
        raise 'Unexpected attachment location' unless File.dirname(path) == File.realpath(folder)
        path
      end
      proof = File.read(attachment.call("trial-host-#{scenario}")).strip
      raise "Wrong UI host for #{scenario}" unless proof == "com.mrsane.SaneHosts.UITestHost #{sha} #{library} #{scenario}"
      images = tags.map do |tag|
        image = attachment.call(tag)
        digest = Digest::SHA256.file(image).hexdigest
        raise "Repeated #{tag}" if seen[digest]
        seen[digest] = true
        yield image
        { name: tag, path: image, sha256: digest }
      end
      [scenario, { label: 'Debug-UI · com.mrsane.SaneHosts.UITestHost', library_sha256: library, sha256: sha, images: images }]
    end
  end
end

