#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'socket'
require 'time'
require 'yaml'
require_relative 'hosts_trial_result'

# Import observations from the Mini GUI run. Manifest steps are identifiers only.
# Legacy scripts/customer_ui_action_executor.rb receipts are revoked by contract.
class SaneHostsCustomerUIActionSweep
  # The shared release check launches one SaneHosts before this sweep runs,
  # so one instance is expected. Two or more means a stale or duplicate copy.
  def self.competing_instance_error(count)
    return nil if count <= 1

    "#{count} SaneHosts instances running; quit the extra copies before customer UI sweep"
  end

  PROJECT_ROOT = File.expand_path('..', __dir__)
  MANIFEST_PATH = File.join(PROJECT_ROOT, 'Tests', 'CustomerUIActions.yml')
  RECEIPT_PATH = File.join(PROJECT_ROOT, '.sane', 'customer_ui_action_receipt.json')
  OUTPUT_RECEIPT_PATH = File.join(PROJECT_ROOT, 'outputs', 'customer_ui_action_receipt.json')
  OUTPUT_DIR = File.join(PROJECT_ROOT, 'outputs', 'customer-ui')
  APP_NAME = 'SaneHosts'
  SANEMASTER = File.join(PROJECT_ROOT, 'scripts', 'SaneMaster.rb')

  # Preserved from the prior Hosts sweep; one create-string updated for current source.
  SOURCE_GUARDS = {
    'onboarding-and-tutorial-entry' => [
      ['SaneHosts/SaneHostsApp.swift', 'WelcomeGateView('],
      ['SaneHosts/SaneHostsApp.swift', '("checkmark", "Use all features for 14 days")'],
      ['SaneHosts/SaneHostsApp.swift', 'LicenseService.directCheckoutURL(appSlug: "sanehosts")'],
      ['SaneHosts/SaneHostsApp.swift', 'Button("Show Tutorial")'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/CoachMarkOverlay.swift', 'Button("Skip Tutorial")'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView.swift', 'MainViewSelectionPolicy.initialSelection'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'currentCustomerCopyUsesTrialThenPurchaseModel'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/CoachMarkOverlayCoordinateTests.swift', 'convertsGlobalToLocalFrame'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'essentialsIsDefaultSelection']
    ],
    'menu-bar-profile-actions' => [
      ['SaneHosts/SaneHostsApp.swift', 'struct MenuBarMenuContent'],
      ['SaneHosts/SaneHostsApp.swift', 'Button(ProtectionUXCopy.turnOffActionTitle)'],
      ['SaneHosts/SaneHostsApp.swift', 'ForEach(store.profiles)'],
      ['SaneHosts/SaneHostsApp.swift', 'Task { await store.activateProfile(profile) }'],
      ['SaneHosts/SaneHostsApp.swift', 'Button(SaneStandardMenu.settingsTitle)'],
      ['SaneHosts/SaneHostsApp.swift', 'Button(SaneStandardMenu.licenseTitle)'],
      ['SaneHosts/SaneHostsApp.swift', 'Button(SaneStandardMenu.aboutAndBugReportTitle)'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'SaneStandardMenu.addCoreUtilityItems'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'loadsWhenStoreIsEmpty']
    ],
    'dock-and-app-menu-commands' => [
      ['SaneHosts/SaneHostsApp.swift', 'struct SaneHostsAppCommands'],
      ['SaneHosts/SaneHostsApp.swift', 'Button("New Profile")'],
      ['SaneHosts/SaneHostsApp.swift', 'Button("Import Blocklist...")'],
      ['SaneHosts/SaneHostsApp.swift', 'Button("Show Tutorial")'],
      ['SaneHosts/SaneHostsApp.swift', 'Button(ProtectionUXCopy.turnOffActionTitle)'],
      ['SaneHosts/SaneHostsApp.swift', 'func applicationDockMenu'],
      ['SaneHosts/SaneHostsApp.swift', 'SaneStandardMenu.openAppItem'],
      ['SaneHosts/SaneHostsApp.swift', 'SaneStandardMenu.addCoreUtilityItems'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'saneHostsSettingsActionsUseSharedOpener'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'directUpdateAction']
    ],
    'quick-actions-and-paid-access-gates' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainViewComponents.swift', 'struct QuickActionButton'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainViewComponents.swift', 'struct TrialCountdownCard'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView.swift', 'allowsUseAfterTrial(hasExpiredProTrial'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'title: "Open Essentials"'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'licenseService.proTrialDaysRemaining'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainViewComponents.swift', 'Text("Paid")'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainViewComponents.swift', 'Button("Buy SaneHosts")'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'Text("ADVANCED TOOLS")'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'proUpsellFeature = .importProfiles'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'proUpsellFeature = .multipleProfiles'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'proUpsellFeature = .downloadablePresets'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Layout.swift', 'proUpsellFeature = .profileMerge'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'Text(ProtectionUXCopy.activePersistence)'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'currentCustomerCopyUsesTrialThenPurchaseModel'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'basicCannotOpenRemoteImport'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'proCanOpenRemoteImport'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'expiredTrialDoesNotFallBackToUnpaidUse'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'expiredTrialMenuRoutesProfileActivationToMainWindowGate'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'trialCountdownCopy'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'activeProtectionCopyIsWiredIntoUI'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/ProSectionIconTests.swift', 'sidebarPassesLiveLicenseStateToPadlock']
    ],
    'profile-lifecycle-actions' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileCreationSheets.swift', 'struct NewProfileSheet'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileCreationSheets.swift', 'try await onCreated(store.create(name: name, colorTag: selectedColor))'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Actions.swift', 'let copy = try await store.duplicate(profile: profile)'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MergeProfilesSheet.swift', 'struct MergeProfilesSheet'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Actions.swift', 'exportProfile(profile)'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Actions.swift', 'deleteWithConfirmation()'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/ProfileStore.swift', 'public func merge(profiles profilesToMerge: [Profile], name: String)'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'createBasicProfile'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'profileSourceDisplayNames'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'existingSelectionIsPreserved'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'singleProfileDeletionUsesConfirmation']
    ],
    'preset-template-import-actions' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileCreationSheets.swift', 'struct TemplatePickerSheet'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/RemoteImportSheet.swift', 'struct RemoteImportSheet'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/RemoteImportSheet+Catalog.swift', 'customURLSection'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/RemoteImportSheet+Import.swift', 'importProgressOverlay'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/RemoteImportSheet+Import.swift', 'store.createMerged('],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/PresetViews.swift', 'struct PresetDetailView'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Models/ProfilePresets.swift', 'public enum ProfilePreset'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/ProfilePresetsTests.swift', 'allProtectionLevelsHaveProperties'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'adBlockingTemplate'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'remoteImportRejectsOversizedFile'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/CustomImportIntegrationTests.swift', 'testCustomURLImport']
    ],
    'activation-deactivation-hosts-write' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Actions.swift', 'func activateProfile(_ profile: Profile)'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/MainView+Actions.swift', 'func deactivateProfile()'],
      ['SaneHosts/SaneHostsApp.swift', 'func activateProfile(_ profile: Profile) async'],
      ['SaneHosts/SaneHostsApp.swift', 'func deactivateProfile() async'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/HostsService.swift', 'public func activateProfile('],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/HostsService.swift', 'deactivateProfile()'],
      ['SaneHosts/SaneHostsApp.swift', 'AppleScriptHostsWriteFallback'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'hostsContentValidatorRejectsInjectedLines'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'hostsContentValidatorAcceptsGeneratedContent'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'mergeSanitizesProfileName'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'userCancellationIsQuiet'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/MainViewGatePolicyTests.swift', 'activationSurfacesUseQuietCancellationMapping']
    ],
    'entry-crud-search-toggle-actions' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailComponents.swift', 'struct AddEntrySheet'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailComponents.swift', 'struct EditEntrySheet'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'searchable(text: $searchText'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'private func entryContextMenu'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'duplicateEntry(_ entry: HostEntry)'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'deleteEntry(_ entry: HostEntry)'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailComponents.swift', 'EntryStatusIcon(isEnabled: entry.isEnabled)'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'validIPv4'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'invalidHostnames'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'generateEntrySanitizesComment'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'enabledCount']
    ],
    'bulk-entry-actions' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'private var bulkActionsBar'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'proUpsellFeature = .bulkOperations'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'bulkEnableSelected()'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'bulkDisableSelected()'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Views/ProfileDetailView.swift', 'bulkDeleteSelected()'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/ProfileStore.swift', 'bulkUpdateEntries'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/ProfileStore.swift', 'bulkRemoveEntries'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'enabledCount'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'createBasicEntry']
    ],
    'settings-license-about-update-support' => [
      ['SaneHosts/SettingsView.swift', 'SaneSettingsContainer'],
      ['SaneHosts/SettingsView.swift', 'case general = "General"'],
      ['SaneHosts/SettingsView.swift', 'case license = "License"'],
      ['SaneHosts/SettingsView.swift', 'case about = "About"'],
      ['SaneHosts/SettingsView.swift', 'SaneSparkleRow'],
      ['SaneHosts/SettingsView.swift', 'LicenseSettingsView'],
      ['SaneHosts/SettingsView.swift', 'SaneAboutView'],
      ['SaneHosts/SaneHostsApp.swift', 'SettingsActionStorage.shared.showSettings(tab: .license)'],
      ['SaneHosts/SaneHostsApp.swift', 'SettingsActionStorage.shared.showSettings(tab: .about)'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'saneHostsSettingsSupportsQueuedTabRouting'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/NavigationSourceTests.swift', 'SettingsActionStorage.shared.capture(openSettings)']
    ],
    'persistence-security-and-release-surfaces' => [
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/ProfileStore.swift', 'private let maxBackups'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/ProfileStore.swift', 'entries: Array(entries.prefix(BlocklistMerge.maxEntries))'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/BlocklistMerge.swift', 'public static let maxEntries = 500_000'],
      ['SaneHosts/SaneHostsApp.swift', 'HostsContentValidator.validate(plan.content'],
      ['SaneHostsHelper/HostsFileReplacer.swift', 'try validate(content)'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Models/ProfilePresets.swift', 'maxBlocklistBytes'],
      ['SaneHostsPackage/Sources/SaneHostsFeature/Services/RemoteSyncService.swift', 'maxDownloadBytes'],
      ['SaneHosts/SaneHostsApp.swift', 'releaseBundleIdentifier: "com.mrsane.SaneHosts"'],
      ['SaneHosts/PrivacyInfo.xcprivacy', 'NSPrivacyTracking'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'mergeSanitizesProfileName'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/SaneHostsFeatureTests.swift', 'remoteImportRejectsOversizedFile'],
      ['SaneHostsPackage/Tests/SaneHostsFeatureTests/ProfilePresetsTests.swift', 'blocklistSourcesMatchIds']
    ]
  }.freeze

  EXECUTABLE = '/Applications/SaneHosts.app/Contents/MacOS/SaneHosts'

  def self.execution_path(argv)
    options = OptionParser.new
    path = nil
    options.on('--execution-evidence PATH') { |value| path = value }
    rest = options.parse(argv)
    raise OptionParser::MissingArgument, '--execution-evidence PATH' unless path
    raise OptionParser::InvalidArgument, rest.join(' ') unless rest.empty?
    path
  end

  def initialize
    @started_at = Time.now.utc
    @run_id = @started_at.strftime('%Y%m%dT%H%M%SZ')
    @artifact_dir = File.join(OUTPUT_DIR, "sweep-#{@run_id}")
    @transcript = []
    @artifacts = {}
    @action_results = {}
    @screenshots = {}
    @used_digests = {}
  end

  def run(path)
    Dir.chdir(PROJECT_ROOT) do
      require_mini!
      refuse_competing_instances!
      FileUtils.mkdir_p(@artifact_dir)
      FileUtils.mkdir_p(File.dirname(RECEIPT_PATH))
      manifest = read_manifest
      @actions = manifest.fetch('actions').reject { |action| action['release_required'] == false }
      @action_ids = @actions.map { |action| action.fetch('id') }
      validate_action_guards!
      load_observations!(path)
      write_receipt!
      verify_written_receipt!
      puts "Customer UI execution receipt accepted: #{relative(RECEIPT_PATH)}"
      puts "Transcript: #{@artifacts.fetch(:runtime_log)}"
    end
  rescue StandardError => e
    warn "Customer UI action sweep failed: #{e.message}"
    write_failure_artifact(e)
    exit 1
  end

  private

  def require_mini!
    host = Socket.gethostname.downcase
    user = ENV.fetch('USER', '').downcase
    return if host.include?('mini') || user == 'stephansmac'

    raise "must run on the Mini; current host=#{host.inspect} user=#{user.inspect}"
  end

  def refuse_competing_instances!
    count = `pgrep -x SaneHosts 2>/dev/null`.lines.map(&:strip).reject(&:empty?).length
    error = self.class.competing_instance_error(count)
    raise error if error
  end

  def read_manifest
    raise "missing #{relative(MANIFEST_PATH)}" unless File.exist?(MANIFEST_PATH)

    manifest = YAML.safe_load(File.read(MANIFEST_PATH), aliases: false)
    raise 'manifest version must be 1' unless manifest['version'].to_i == 1
    raise "manifest app must be #{APP_NAME}" unless manifest['app'].to_s == APP_NAME
    raise 'manifest has no actions' unless manifest['actions'].is_a?(Array) && manifest['actions'].any?

    manifest
  end

  def validate_action_guards!
    missing_guard = @action_ids - SOURCE_GUARDS.keys
    extra_guard = SOURCE_GUARDS.keys - @action_ids
    raise "missing source guards for action(s): #{missing_guard.join(', ')}" unless missing_guard.empty?
    raise "source guards not present in manifest: #{extra_guard.join(', ')}" unless extra_guard.empty?

    all_issues = []
    @action_ids.each do |action_id|
      issues = []
      SOURCE_GUARDS.fetch(action_id).each do |path, needle|
        absolute = File.join(PROJECT_ROOT, path)
        unless File.exist?(absolute)
          issues << "missing proof file #{path}"
          next
        end
        next if needle.nil?

        contents = File.read(absolute)
        issues << "#{path} missing #{needle.inspect}" unless contents.include?(needle)
      end
      all_issues << "#{action_id}: #{issues.join('; ')}" unless issues.empty?
    end
    raise all_issues.join("\n") unless all_issues.empty?

    @transcript << "source_guards=passed actions=#{@action_ids.length}"
  end

  def observed_file(path, executable = EXECUTABLE)
    absolute = File.realpath(path)
    unless absolute.start_with?(File.realpath(OUTPUT_DIR) + '/') && File.size?(absolute) && File.file?(absolute)
      raise "invalid evidence path: #{path}"
    end
    raise "November portfolio evidence: #{path}" if absolute.include?('20261112')

    raise "stale evidence: #{path}" unless File.mtime(absolute) > File.mtime(executable) && File.mtime(absolute) <= Time.now
    relative(absolute)
  end

  def observed_text(value, forbidden)
    raise 'missing observed state' unless value.is_a?(String) && !value.strip.empty?
    normalized = value.downcase.split.join(' ')
    if forbidden.any? { |text| normalized == text || (text.size >= 12 && normalized.include?(text)) }
      raise 'copied manifest text is not an observation'
    end
    value.strip
  end

  # Original November 12 images and December 14–15 receipts, even after renaming.
  REVOKED_IMAGES = File.readlines(File.join(__dir__, 'customer_ui_revoked_screenshots.sha256'), chomp: true).freeze
  TRIAL_LABEL = 'QA build, same commit, fixture flag on'
  TRIAL_ACTIONS = %w[onboarding-and-tutorial-entry quick-actions-and-paid-access-gates].freeze

  def verify_configuration!(session, release_hash, qa: false)
    label = qa ? TRIAL_LABEL : 'Release'
    raise "expected #{label} capture" unless session.fetch('configuration') == label
    sha = session.fetch('build_sha256')
    raise 'incorrect executable for capture' unless sha.match?(/\A[0-9a-f]{64}\z/) && (sha == release_hash) != qa
    raise 'stale source revision' unless session.fetch('commit') == `git rev-parse HEAD`.strip
    return unless qa

    raise 'QA evidence restricted to trial paths' unless TRIAL_ACTIONS.include?(session.fetch('action_id'))
    raise 'QA evidence requires a fixture flag' unless session.fetch('fixture_flag') == 'DEBUG'
  end

  def check_capture!(id, digest, old_hashes)
    if REVOKED_IMAGES.include?(digest) || old_hashes.include?(digest) || @used_digests.key?(digest)
      raise "#{id}: reused screenshot"
    end
    @used_digests[digest] = id
  end

  def verify_launch!(record, screenshot)
    launch = File.read(observed_file(File.join(File.dirname(screenshot), 'launch.log')))
    pid = record.fetch('pid')
    build = record.fetch('build_sha256')
    raise 'sane_test did not verify this executable' unless launch.lines.map(&:strip).include?("Executable SHA-256: #{build}")
    raise 'wrong sane_test PID' unless launch.match?(/Running canonical app at .*\/SaneHosts\.app \(PID: #{pid}\)$/)
    path = launch[/^Live log: (.+\/live\.log) \(saved until /, 1]
    root = File.realpath(File.join(PROJECT_ROOT, 'outputs/runtime-logs'))
    raise 'missing sane_test runtime log' unless path && File.realpath(path).start_with?(root + '/') && File.size?(path)
    receipt = JSON.parse(File.read(File.join(File.dirname(path), 'receipt.json')))
    validate_capture_time!(receipt, path, pid, File.mtime(screenshot))
  end

  def validate_capture_time!(receipt, path, pid, time)
    unless receipt['app'] == 'SaneHosts' && receipt['app_pids'] == [pid] && receipt['log_path'] == path &&
           receipt['state'] == 'stopped' && receipt['stop_reason'] == 'app_exited' &&
           time.between?(Time.iso8601(receipt.fetch('launch_confirmed_at')), Time.iso8601(receipt.fetch('stopped_at')))
      raise 'screenshot outside the verified sane_test session'
    end
  end

  def trial_state!(session)
    rows = session.fetch('events').flat_map { |e| [e.fetch('before'), e.fetch('after')] }
    return :expired if rows.any? { |row| row.match?(/your 14-day trial has ended/i) }
    return :active if rows.any? { |row| row.match?(/\b(?:[1-9]|1[0-4]) days? left in trial/i) }
    raise 'missing observed trial state'
  end

  def verify_session!(record, id, build, digest, log)
    raise "#{id}: wrong action session" unless record.fetch('action_id') == id
    raise "#{id}: wrong session binary" unless record.fetch('build_sha256') == build
    raise "#{id}: wrong session screenshot" unless record.fetch('screenshot_sha256') == digest
    pid = record.fetch('pid')
    raise "#{id}: invalid app PID" unless pid.is_a?(Integer) && pid.positive?
    raise "#{id}: wrong app session" unless File.foreach(log).any? { |line| line.include?("SaneHosts[#{pid}:") }
    raise "#{id}: unrelated app log" unless record.fetch('app_log_sha256') == Digest::SHA256.file(log).hexdigest
    hashes = %w[hosts_before hosts_after].map { |key| record.fetch(key) }
    unless hashes.uniq.size == 1 && hashes.first.match?(/\A[0-9a-f]{64}\z/) && record.fetch('hosts_unchanged') == true
      raise "#{id}: real hosts file changed during isolated sweep"
    end
    fixture = observed_file(record.fetch('fixture'))
    raise "#{id}: wrong fixture" unless Digest::SHA256.file(fixture).hexdigest == record.fetch('fixture_sha256')
    state = JSON.parse(File.read(fixture))
    unless state['action_id'] == id && state['status'] == 'established' && %w[initial final].all? { |key| state[key].is_a?(Hash) && !state[key].empty? }
      raise "#{id}: missing fixture readback"
    end
    fixture
  end

  def check_steps!(id, steps, events, forbidden)
    raise "#{id}: missing executed events" unless steps.any? && steps.size == events.size
    seen = {}
    steps.each_with_index do |step, index|
      raise "#{id}: missing step #{index + 1}" unless step.fetch('step') == index + 1
      event = events.fetch(index)
      raise "#{id}: trace order mismatch" unless event == step
      values = %w[before action after].map { |key| observed_text(step.fetch(key), forbidden).downcase.split.join(' ') }
      raise "#{id}: no state transition" if values.first == values.last
      raise "#{id}: repeated observation" if seen.key?(values)
      seen[values] = true
    end
  end

  def load_observations!(path)
    observations = JSON.parse(File.read(observed_file(path)))
    native = observations['native_trials']
    if native
      trials_by_state = HostsTrialResult.read!(native.fetch('result'), native.fetch('host'), PROJECT_ROOT, EXECUTABLE) do |image|
        raise 'Invalid UI test image' unless valid_screenshot?(relative(image))
        check_capture!('native trial', Digest::SHA256.file(image).hexdigest, [])
      end
    end
    build = Digest::SHA256.file(EXECUTABLE).hexdigest
    old_images = Dir.glob(File.join(PROJECT_ROOT, 'outputs', '{customer-ui/portfolio-20261112,visual-audit-20261112-*}', '**', '*.png'))
    old_hashes = old_images.map { |file| Digest::SHA256.file(file).hexdigest }
    @actions.each do |action|
      id = action.fetch('id')
      row = observations.fetch(id)
      raise "#{id}: build mismatch" unless row.fetch('build_sha256') == build
      raise "#{id}: execution failed" unless row.fetch('status') == 'passed'
      raise "#{id}: proof level mismatch" unless row.fetch('proof_level') == action.fetch('required_proof_level')
      shot = observed_file(row.fetch('screenshot'))
      log = observed_file(row.fetch('app_log'))
      trace = observed_file(row.fetch('trace'))
      digest = Digest::SHA256.file(shot).hexdigest
      raise "#{id}: invalid screenshot" unless valid_screenshot?(shot) && digest == row.fetch('screenshot_sha256')
      check_capture!(id, digest, old_hashes)
      raise "#{id}: trace mismatch" unless Digest::SHA256.file(trace).hexdigest == row.fetch('trace_sha256')
      session = JSON.parse(File.read(trace))
      verify_configuration!(session, build)
      verify_launch!(session, shot)
      fixture = verify_session!(session, id, build, digest, log)
      @screenshots[id] = shot
      forbidden = @actions.flat_map { |entry| %w[user_inputs expected_outputs steps].flat_map { |key| Array(entry[key]) } }
      forbidden += Array(action.dig('functional_state', 'setup_steps'))
      forbidden << action.dig('functional_state', 'description')
      forbidden = forbidden.compact.map { |text| text.downcase.split.join(' ') }
      steps = row.fetch('observations')
      raise "#{id}: incomplete observations" unless steps.is_a?(Array) && steps.size == action.fetch('steps').size
      check_steps!(id, steps, session.fetch('events'), forbidden)
      raise "#{id}: missing explicit safe boundary" unless session.fetch('scope') == 'isolated fixture'
      artifacts = { 'screenshot' => shot, 'log' => log, 'mini_runtime' => trace }
      state = write_json_artifact("#{id}.json", row.merge('action_id' => id, 'state' => 'established'))
      artifacts['fixture'] = fixture
      trial_evidence = []
      if TRIAL_ACTIONS.include?(id) && native
        states = id == 'quick-actions-and-paid-access-gates' ? %w[activeTrial lastDay expired] : %w[welcome]
        trial_evidence = states.map { |key| trials_by_state.fetch(key).merge(result: native.fetch('result')) }
      elsif TRIAL_ACTIONS.include?(id)
        trials = row.fetch('trial_sessions')
        raise "#{id}: missing trial sessions" if !trials.is_a?(Array) || trials.empty?
        trial_evidence = trials.map { |file| { label: TRIAL_LABEL, path: file } }
        states = trials.map do |trial_path|
          trial_file = observed_file(trial_path)
          trial = JSON.parse(File.read(trial_file))
          verify_configuration!(trial, build, qa: true)
          image = observed_file(trial.fetch('screenshot'))
          trial_log = observed_file(trial.fetch('app_log'))
          trial_digest = Digest::SHA256.file(image).hexdigest
          raise "#{id}: invalid trial photo" unless valid_screenshot?(image)
          check_capture!(id, trial_digest, old_hashes)
          verify_launch!(trial, image)
          verify_session!(trial, id, trial.fetch('build_sha256'), trial_digest, trial_log)
          observed_text(trial.fetch('outcome'), forbidden)
          trial_state!(trial)
        end
        required = id == 'quick-actions-and-paid-access-gates' ? %i[active expired] : [:active]
        raise "#{id}: incomplete trial coverage" unless (required - states).empty?
      end
      artifacts['state_receipt'] = state if action.fetch('required_evidence_types').include?('state_receipt')
      @action_results[id] = {
        status: row.fetch('status'), proof_level: row.fetch('proof_level'), build_sha256: build,
        configuration: session.fetch('configuration'),
        trial_evidence: trial_evidence,
        functional_state: { status: 'established', detail: steps.first.fetch('before') },
        inputs: steps.map { |step| step.fetch('action') },
        output_assertions: steps.map { |step| step.fetch('after') },
        workflow: {
          runner: relative(__FILE__), outcome: steps.last.fetch('after'),
          steps_completed: steps.map { |step| action.fetch('steps').fetch(step.fetch('step') - 1) },
          artifacts: artifacts.values.uniq
        },
        evidence: artifacts.map { |type, file| evidence(type, "#{id} #{type} sha256=#{Digest::SHA256.file(file).hexdigest}", path: file) }
      }
      @transcript << "#{id} #{build} #{digest} #{trace}"
    end
    @artifacts[:runtime_log] = write_text_artifact('customer-action-runtime.log', @transcript.join("\n"))
  end

  def write_receipt!
    report = customer_ui_contract_report
    receipt = {
      app: APP_NAME,
      status: 'passed',
      host: Socket.gethostname,
      generated_at: @started_at.iso8601,
      manifest_sha256: report.fetch('manifest_sha256'),
      source_fingerprint: report.fetch('source_fingerprint'),
      tested_action_ids: @action_ids,
      action_results: @action_results,
      screenshots: @screenshots.values,
      evidence: {
        sweep_mode: 'Mini GUI execution observations',
        transcript: @transcript,
        artifacts: @artifacts
      }
    }
    payload = "#{JSON.pretty_generate(receipt)}\n"
    [RECEIPT_PATH, OUTPUT_RECEIPT_PATH].each do |path|
      FileUtils.cp(path, File.join(@artifact_dir, "prior-#{File.basename(File.dirname(path))}.json")) if File.file?(path)
      File.write(path, payload)
    end
  end

  def customer_ui_contract_report
    out, err, status = Open3.capture3(
      { 'SANEMASTER_SUPPRESS_WORKFLOW_RECEIPT' => '1' },
      SANEMASTER, 'customer_ui_contract', '--json', '--no-exit'
    )
    raise "customer_ui_contract failed: #{out}#{err}" unless status.success?

    json_text = out.lines.drop_while { |line| !line.lstrip.start_with?('{') }.join
    raise "customer_ui_contract missing JSON: #{out}#{err}" if json_text.strip.empty?

    JSON.parse(json_text)
  end

  def verify_written_receipt!
    report = customer_ui_contract_report
    return if report['ok'] == true && Array(report['issues']).empty?

    [RECEIPT_PATH, OUTPUT_RECEIPT_PATH].each do |path|
      prior = File.join(@artifact_dir, "prior-#{File.basename(File.dirname(path))}.json")
      FileUtils.mv(path, File.join(@artifact_dir, "rejected-#{File.basename(File.dirname(path))}.json"))
      FileUtils.cp(prior, path) if File.file?(prior)
    end
    issues = Array(report['issues'])
    detail = issues.empty? ? 'shared customer UI contract returned ok=false' : issues.join(' | ')
    raise "Written customer UI receipt failed shared contract validation: #{detail}"
  end

  def evidence(type, detail, path: nil)
    detail = detail.to_s.strip
    raise "Blank evidence detail for #{type}" if detail.empty?

    item = { type: type, detail: detail }
    item[:path] = path if path
    item
  end

  def relative(path)
    path.sub(%r{\A#{Regexp.escape(PROJECT_ROOT)}/?}, '')
  end

  def write_json_artifact(name, payload)
    write_text_artifact(name, "#{JSON.pretty_generate(payload)}\n")
  end

  def write_text_artifact(name, body)
    path = File.join(@artifact_dir, name)
    File.write(path, body)
    relative(path)
  end

  def write_failure_artifact(error)
    FileUtils.mkdir_p(OUTPUT_DIR)
    path = File.join(OUTPUT_DIR, "customer-ui-action-sweep-failed-#{@run_id}.txt")
    File.write(path, ([error.message, *Array(error.backtrace)] + @transcript).join("\n") + "\n")
    warn "Failure transcript: #{relative(path)}"
  rescue StandardError
    nil
  end

  def valid_screenshot?(path)
    absolute = File.join(PROJECT_ROOT, path)
    return false unless File.size?(absolute)

    out, status = Open3.capture2e('sips', '-g', 'pixelWidth', '-g', 'pixelHeight', absolute)
    return false unless status.success?

    width = out[/pixelWidth:\s*(\d+)/, 1].to_i
    height = out[/pixelHeight:\s*(\d+)/, 1].to_i
    width >= 80 && height >= 80
  end

end

if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
  begin
    SaneHostsCustomerUIActionSweep.new.run(SaneHostsCustomerUIActionSweep.execution_path(ARGV))
  rescue OptionParser::ParseError => e
    abort e.message
  end
end
