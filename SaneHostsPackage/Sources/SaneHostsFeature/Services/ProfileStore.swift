import Foundation
import OSLog
import SwiftUI

private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "ProfileStore")

public extension Notification.Name {
    static let profileStoreDidChange = Notification.Name("profileStoreDidChange")
}

public enum ProfileStoreBootstrapPolicy {
    public static func shouldLoad(profileCount: Int, isLoading: Bool) -> Bool {
        profileCount == 0 && !isLoading
    }
}

public enum ProfileStoreEssentialsPolicy {
    public static func needsEssentialsProfile(profiles: [Profile]) -> Bool {
        !profiles.contains { $0.name.caseInsensitiveCompare(ProfilePreset.essentials.displayName) == .orderedSame }
    }

    /// First-run used to persist a zero-entry Essentials stub when bundled
    /// lists were missing. That stub must be refilled, not treated as done.
    public static func emptyEssentialsProfile(in profiles: [Profile]) -> Profile? {
        profiles.first { profile in
            profile.name.caseInsensitiveCompare(ProfilePreset.essentials.displayName) == .orderedSame
                && profile.entryCount == 0
        }
    }
}

@MainActor
@Observable
public final class ProfileStore {
    // MARK: - Shared Instance

    /// The hosts file every screenshot and test run uses instead of the Mac's own.
    nonisolated static let fixtureHostsName = "isolated-hosts"

    public static let shared: ProfileStore = {
        let store = if let root = fixtureStorageRoot() {
            ProfileStore(storageRootURL: root, systemHostsURL: fixtureHostsURL(in: root))
        } else {
            ProfileStore()
        }
        store.applyActiveProfile = { store in
            try await ProtectionController.reapplyActiveProfile(requireUnlock: false, store: store)
        }
        return store
    }()

    /// Screenshot and test runs read and write this file instead of the Mac's own.
    nonisolated static func fixtureHostsURL(in root: URL) -> URL {
        let url = root.appendingPathComponent(fixtureHostsName)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? (HostsFileText.standardLines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    private nonisolated static let temporaryRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("SaneHosts-fixture-" + UUID().uuidString, isDirectory: true)

    /// Never fall back to the live store in a fixture or hosted package test.
    /// FileManager user-domain URLs can ignore HOME / CFFIXED_USER_HOME.
    nonisolated static func fixtureStorageRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let hosted = ["XCTestConfigurationFilePath", "XCTestSessionIdentifier", "XCTestBundlePath"]
            .contains { environment[$0] != nil }
        guard hosted || environment["SANEHOSTS_CUSTOMER_UI_FIXTURE"] == "1" else { return nil }
        guard let path = environment["SANEHOSTS_FIXTURE_STORAGE"], path.hasPrefix("/"),
              !path.contains("\0"), !path.split(separator: "/").contains("..") else { return temporaryRoot }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard url.lastPathComponent == "fixture-home" || url.lastPathComponent.hasPrefix("sanehosts-fixture-")
        else { return temporaryRoot }
        return url
    }

    nonisolated static func validateFixtureHosts(_ url: URL) throws {
        let root = url.deletingLastPathComponent()
        let files = FileManager.default
        let folder = try files.attributesOfItem(atPath: root.path)
        let file = try files.attributesOfItem(atPath: url.path)
        guard url.lastPathComponent == fixtureHostsName,
              folder[.type] as? FileAttributeType == .typeDirectory,
              file[.type] as? FileAttributeType == .typeRegular,
              file[.referenceCount] as? Int == 1,
              (file[.size] as? Int64 ?? .max) <= 25 * 1024 * 1024,
              url.resolvingSymlinksInPath().lastPathComponent == fixtureHostsName
        else { throw HostsServiceError.invalidContent }
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: .profileStoreDidChange, object: nil)
    }

    // MARK: - Properties

    public private(set) var profiles: [Profile] = []
    public private(set) var activeProfile: Profile?
    public private(set) var systemEntries: [HostEntry] = []
    public private(set) var isLoading = false
    public private(set) var error: ProfileStoreError?

    /// Most recent large-profile hydration failure, kept for diagnostics
    /// reports (customer payloads previously carried no trace of these).
    /// Cleared by the next successful hydration.
    public private(set) var lastHydrationIssue: String?

    /// Why the hosts file could not be read. Profiles still load and can be
    /// edited, but nothing is written until the file reads again.
    public private(set) var unreadableProfiles: [String] = []
    public private(set) var foundProtectionOff = false
    public private(set) var hostsFileIssue: String?

    /// The hosts file holds rules from a profile this Mac no longer has.
    public private(set) var orphanedRulesName: String?

    /// Lists that did not download when Essentials was made on first launch.
    public private(set) var essentialsMissingLists: [String] = []

    /// Set when an edit to the active profile was saved but could not be applied.
    public private(set) var applyIssue: String?

    /// Writes the active profile to the hosts file again after an edit. Set by
    /// `shared`; a store made for a test writes nothing unless the test sets it.
    var applyActiveProfile: (@MainActor (ProfileStore) async throws -> String?)?
    private var applyTask: Task<Void, Never>?
    private var needsApply = false

    private let changeQueue = ChangeQueue()

    private let fileManager = FileManager.default
    private let parser = HostsParser()
    private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var hasRepairedStorage = false
    @ObservationIgnored private var pendingWrites = Set<UUID>()
    private let profilesDirectoryURL: URL
    private let backupsDirectoryURL: URL
    private let systemHostsURL: URL
    private let fixtureEssentials: [HostEntry]?

    private let maxBackupsPerProfile = 3
    private let largeProfilePreviewEntryLimit: Int
    private let largeProfileSummaryThresholdBytes: Int64

    // MARK: - Initialization

    public init() {
        let fixture = Self.fixtureStorageRoot()
        let base: URL
        if let fixture {
            base = fixture
        } else {
            guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                fatalError("Application Support directory unavailable")
            }
            base = directory.appendingPathComponent("SaneHosts", isDirectory: true)
        }
        profilesDirectoryURL = base.appendingPathComponent("Profiles", isDirectory: true)
        backupsDirectoryURL = base.appendingPathComponent("Backups", isDirectory: true)
        systemHostsURL = fixture.map(Self.fixtureHostsURL(in:)) ?? URL(fileURLWithPath: "/etc/hosts")
        fixtureEssentials = nil
        largeProfilePreviewEntryLimit = 100
        largeProfileSummaryThresholdBytes = 2 * 1024 * 1024
    }

    init(
        storageRootURL: URL,
        systemHostsURL: URL,
        largeProfilePreviewEntryLimit: Int = 100,
        largeProfileSummaryThresholdBytes: Int64 = 2 * 1024 * 1024,
        fixtureEssentials: [HostEntry]? = nil
    ) {
        profilesDirectoryURL = storageRootURL.appendingPathComponent("Profiles", isDirectory: true)
        backupsDirectoryURL = storageRootURL.appendingPathComponent("Backups", isDirectory: true)
        self.systemHostsURL = systemHostsURL
        self.fixtureEssentials = fixtureEssentials
        self.largeProfilePreviewEntryLimit = largeProfilePreviewEntryLimit
        self.largeProfileSummaryThresholdBytes = largeProfileSummaryThresholdBytes
    }

    // MARK: - Loading

    public func load() async {
        if let loadTask {
            logger.debug("Joining in-flight profile load")
            await loadTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await performLoad()
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private func performLoad() async {
        logger.debug(" load() started")
        isLoading = true
        error = nil
        unreadableProfiles = []

        do {
            logger.debug(" Creating profiles directory...")
            try createProfilesDirectoryIfNeeded(reload: true)

            // An unreadable hosts file must never hide the profiles.
            let hostsFile = await readSystemHosts()

            logger.debug("Loading profiles...")
            try await loadProfiles()
            let profCount = profiles.count
            logger.debug("Loaded \(profCount) profiles")

            if !unreadableProfiles.isEmpty { throw ProfileStoreError.loadFailed(unreadableProfiles.joined(separator: ", ")) }
            if profiles.isEmpty, let hostsFile {
                logger.debug(" First run - checking for existing user hosts entries...")
                try await migrateExistingSystemHosts(hostsFile)
            }
            if let hostsFile {
                await matchActiveProfile(to: hostsFile)
            }

            // Basic must always have the free Essentials profile, even when
            // first-run migration created an "Existing Entries" profile.
            if ProfileStoreEssentialsPolicy.needsEssentialsProfile(profiles: profiles) {
                logger.debug(" Essentials profile missing, creating Essentials preset...")
                await createEssentialsProfile()
            } else if let emptyEssentials = ProfileStoreEssentialsPolicy.emptyEssentialsProfile(in: profiles) {
                logger.debug(" Essentials profile is empty, refilling preset lists...")
                await refillEssentialsProfile(emptyEssentials)
            }
        } catch {
            logger.debug(" ERROR: \(error.localizedDescription)")
            self.error = .loadFailed(error.localizedDescription)
        }

        let finalCount = profiles.count
        logger.debug("load() completed, profiles: \(finalCount)")
        isLoading = false
        notifyChange()
    }

    private func createProfilesDirectoryIfNeeded(reload: Bool = false) throws {
        if hasRepairedStorage, !reload { return }
        let root = profilesDirectoryURL.deletingLastPathComponent()
        let archive = backupArchive
        for folder in [root, profilesDirectoryURL, backupsDirectoryURL] {
            if !fileManager.fileExists(atPath: folder.path) {
                try fileManager.createDirectory(
                    at: folder, withIntermediateDirectories: folder == root,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            try archive.validateRoot(folder)
        }
        try archive.protectStoragePermissions()
        hasRepairedStorage = true
    }

    // MARK: - Preset Profiles

    private func createEssentialsProfile() async {
        logger.debug("Creating Essentials preset profile...")

        do {
            let entries = try await loadEssentialsEntries()
            guard !entries.isEmpty else {
                logger.debug("Skipping empty Essentials create; lists were not available")
                return
            }

            _ = try await saveCreatedProfile(ProfilePreset.essentials.createProfile(with: entries))
            logger.debug("Essentials profile created with \(entries.count) entries")
        } catch {
            logger.debug("Failed to load Essentials preset: \(error.localizedDescription)")
        }
    }

    private func refillEssentialsProfile(_ profile: Profile) async {
        do {
            let entries = try await loadEssentialsEntries()
            guard !entries.isEmpty else {
                logger.debug("Essentials refill found no lists yet")
                return
            }
            var updated = profile
            updated.entries = entries
            updated.colorTag = ProfilePreset.essentials.colorTag
            try await save(profile: updated)
            logger.debug("Refilled Essentials with \(entries.count) entries")
        } catch {
            logger.debug("Failed to refill Essentials: \(error.localizedDescription)")
        }
    }

    /// Nobody chose Essentials on first launch, so it is made from the lists that
    /// did download and the window names the ones that did not.
    private func loadEssentialsEntries() async throws -> [HostEntry] {
        if let fixtureEssentials { return fixtureEssentials }
        let local = await PresetManager.shared.availableEntries(for: .essentials, allowNetworkFetch: false)
        if local.missing.isEmpty {
            essentialsMissingLists = []
            return local.entries
        }
        let downloaded = await PresetManager.shared.availableEntries(for: .essentials, allowNetworkFetch: true)
        essentialsMissingLists = downloaded.entries.isEmpty ? [] : downloaded.missing
        return downloaded.entries
    }

    /// Stops and names the list when one does not download, so a protection
    /// level never exists with part of its protection missing.
    public func createProfile(from preset: ProfilePreset) async throws {
        logger.debug("Creating profile from preset: \(preset.displayName)")

        let entries = try await PresetManager.shared.loadEntries(for: preset)
        _ = try await saveCreatedProfile(preset.createProfile(with: entries))

        logger.debug("Created \(preset.displayName) with \(entries.count) entries")
    }

    // MARK: - Backup & Recovery

    /// Backup, recovery, and storage-permission enforcement. Computed because
    /// the storage directories can be overridden per instance for tests.
    private var backupArchive: ProfileBackupArchive {
        ProfileBackupArchive(
            profilesDirectoryURL: profilesDirectoryURL,
            backupsDirectoryURL: backupsDirectoryURL,
            maxBackupsPerProfile: maxBackupsPerProfile
        )
    }

    /// Returns nil, and says why in `hostsFileIssue`, when the file can't be read.
    private func readSystemHosts() async -> HostsFileText? {
        let url = systemHostsURL
        let parser = parser
        do {
            let (file, entries) = try await Task.detached(priority: .userInitiated) {
                let file = try HostsFileText(HostsService.readLiveFile(at: url))
                let lines = parser.parse(file.outsideLines.joined(separator: "\n"))
                return (file, parser.extractSystemEntries(from: parser.extractEntries(from: lines)))
            }.value
            hostsFileIssue = nil
            systemEntries = entries
            return file
        } catch {
            logger.error("Hosts file not readable: \(error.localizedDescription)")
            hostsFileIssue = error.localizedDescription
            return nil
        }
    }

    /// The hosts file decides what is really on. If the app stopped between
    /// writing the file and saving the profile, the two disagree.
    private func matchActiveProfile(to file: HostsFileText) async {
        orphanedRulesName = nil
        guard file.hasSection else {
            // A legacy header may still cover rules. An unreadable file never reaches here.
            guard !file.hadOldHeader, activeProfile != nil else { return }
            do {
                try await recordMissingProtection()
            } catch {
                // Even if storage is unavailable, do not reapply stale rules this session.
                activeProfile = nil
                for index in profiles.indices { profiles[index].isActive = false }
                logger.error("Could not save inactive profile: \(error.localizedDescription)")
            }
            return
        }

        let match: Profile? = if let id = file.sectionProfileID {
            profiles.first { $0.id == id }
        } else if let activeProfile, HostsSanitizer.comment(activeProfile.name) == file.sectionProfileName {
            activeProfile
        } else {
            // Another account can have a profile with the same name.
            nil
        }

        if let match {
            guard activeProfile?.id != match.id else { return }
            do {
                try await markAsActive(profile: match)
            } catch {
                logger.error("Could not mark \(match.name) active: \(error.localizedDescription)")
            }
        } else {
            activeProfile = nil
            for index in profiles.indices { profiles[index].isActive = false }
            orphanedRulesName = file.sectionProfileName ?? "another profile"
        }
    }

    private var directoryLoader: ProfileDirectoryLoader {
        ProfileDirectoryLoader(
            profilesDirectoryURL: profilesDirectoryURL,
            backupsDirectoryURL: backupsDirectoryURL,
            largeProfilePreviewEntryLimit: largeProfilePreviewEntryLimit,
            largeProfileSummaryThresholdBytes: largeProfileSummaryThresholdBytes,
            archive: backupArchive
        )
    }

    private func loadProfiles() async throws {
        let result = try await directoryLoader.load { recovered in
            try await self.persist(recovered, creating: true)
        }

        unreadableProfiles = result.unreadable
        profiles = result.profiles.sorted { $0.sortOrder < $1.sortOrder || ($0.sortOrder == $1.sortOrder && $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending) }
        activeProfile = profiles.first { $0.isActive }
    }

    public func fullProfile(for profile: Profile) async throws -> Profile {
        guard profile.hasPartialEntries else { return profile }
        let fileURL = profileFileURL(for: profile.id)
        do {
            let archive = backupArchive
            try archive.validateDirectories()
            let original = try archive.stamp(fileURL)
            let fullProfile = try await Task.detached(priority: .userInitiated) {
                let data = try Data(contentsOf: fileURL)
                let fullProfile = try JSONDecoder().decode(Profile.self, from: data)
                guard fullProfile.id == profile.id, try archive.stamp(fileURL) == original else {
                    throw ProfileStoreError.invalidProfileIdentity("Stored profile ID does not match its summary or filename")
                }
                return fullProfile
            }.value
            lastHydrationIssue = nil
            return fullProfile
        } catch {
            lastHydrationIssue = "Hydrating '\(profile.name)' failed: \(error.localizedDescription)"
            throw error
        }
    }

    /// On first run, copies the customer's own hosts entries into an "Existing
    /// Entries" profile. The lines themselves stay in the hosts file.
    private func migrateExistingSystemHosts(_ file: HostsFileText) async throws {
        let parser = parser
        let userEntries = await Task.detached(priority: .userInitiated) {
            let lines = parser.parse(file.outsideLines.joined(separator: "\n"))
            return parser.extractUserEntries(from: parser.extractEntries(from: lines)).map { entry in
                var own = entry
                own.isUserAdded = true
                return own
            }
        }.value

        guard !userEntries.isEmpty else {
            logger.debug(" No user entries found in /etc/hosts, skipping migration")
            return
        }

        let existing = Profile(
            name: "Existing Entries",
            entries: userEntries,
            isActive: false,
            source: .system,
            colorTag: .gray,
            sortOrder: 0
        )
        _ = try await saveCreatedProfile(existing)
        logger.debug(" Created 'Existing Entries' profile with \(userEntries.count) entries")
    }

    // MARK: - CRUD Operations

    private var nextSortOrder: Int {
        (profiles.lazy.map(\.sortOrder).max() ?? -1) + 1
    }

    private func sanitizedName(_ name: String) throws -> String {
        let cleaned = HostsSanitizer.comment(name)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard !cleaned.isEmpty else {
            throw ProfileStoreError.invalidName("Name cannot be empty")
        }
        let maxLength = 100
        return String(cleaned.prefix(maxLength))
    }

    public func create(name: String, from template: ProfileTemplate? = nil, colorTag: ProfileColor? = nil) async throws -> Profile {
        let safeName = try sanitizedName(name)
        let profile = Profile(
            name: safeName,
            entries: template?.entries ?? [],
            isActive: false,
            colorTag: colorTag ?? template?.colorTag ?? .gray,
            sortOrder: nextSortOrder
        )

        return try await saveCreatedProfile(profile)
    }

    public func createRemote(name: String, url: URL, entries: [HostEntry]) async throws -> Profile {
        try await createImported(
            name: name,
            entries: entries,
            source: .remote(url: url, lastFetched: Date()),
            colorTag: .blue,
            sourceURLs: nil
        )
    }

    public func createMerged(name: String, entries: [HostEntry], sourceCount: Int, sourceURLs: [URL]? = nil) async throws -> Profile {
        try await createImported(
            name: name,
            entries: entries,
            source: .merged(sourceCount: sourceCount),
            colorTag: .purple,
            sourceURLs: sourceURLs
        )
    }

    private func createImported(
        name: String,
        entries: [HostEntry],
        source: ProfileSource,
        colorTag: ProfileColor,
        sourceURLs: [URL]?
    ) async throws -> Profile {
        let profile = try Profile(
            name: sanitizedName(name),
            entries: Array(entries.prefix(BlocklistMerge.maxEntries)),
            isActive: false,
            source: source,
            colorTag: colorTag,
            sortOrder: nextSortOrder,
            sourceURLs: sourceURLs,
            listsUpdatedAt: Date()
        )
        return try await saveCreatedProfile(profile)
    }

    private func saveCreatedProfile(_ profile: Profile) async throws -> Profile {
        try createProfilesDirectoryIfNeeded()
        try await persist(profile, creating: true)
        insertProfile(profile)
        notifyChange()
        return profile
    }

    private func insertProfile(_ profile: Profile) {
        let appendInOrder = profiles.last.map { $0.sortOrder < profile.sortOrder } ?? true
        profiles.append(profile)
        if !appendInOrder { sortProfiles() }
    }

    private func sortProfiles() {
        profiles.sort { lhs, rhs in
            lhs.sortOrder < rhs.sortOrder ||
                (lhs.sortOrder == rhs.sortOrder && lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending)
        }
    }

    private func profileFileURL(for id: UUID) -> URL {
        profilesDirectoryURL.appendingPathComponent("\(id.uuidString).json")
    }

    /// Writes off the main thread; large profiles take a while to encode.
    public func save(profile: Profile) async throws {
        guard !profile.hasPartialEntries else {
            throw ProfileStoreError.partialProfileRequiresHydration
        }
        guard profiles.contains(where: { $0.id == profile.id }) else { throw ProfileStoreError.profileNotFound }
        var updatedProfile = profile
        updatedProfile.modifiedAt = Date()
        try await persist(updatedProfile, creating: false)

        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = updatedProfile
        }
        if activeProfile?.id == profile.id {
            activeProfile = updatedProfile
        }
        notifyChange()
    }

    private func persist(_ profile: Profile, creating: Bool) async throws {
        guard pendingWrites.insert(profile.id).inserted else {
            throw ProfileStoreError.saveFailed("This profile is being saved. Wait and try again.")
        }
        defer { pendingWrites.remove(profile.id) }

        let archive = backupArchive
        if !creating { try archive.validateDirectories() }
        let original = creating ? nil : try archive.stamp(profileFileURL(for: profile.id))
        try await Task.detached(priority: .userInitiated) {
            let data = try JSONEncoder().encode(profile)
            try archive.write(data, id: profile.id, replacing: original)
        }.value
    }

    public func delete(profile: Profile) async throws {
        guard !pendingWrites.contains(profile.id) else {
            throw ProfileStoreError.saveFailed("Wait for the profile to finish saving before deleting it.")
        }
        guard let current = profiles.first(where: { $0.id == profile.id }) else {
            throw ProfileStoreError.profileNotFound
        }
        guard !profile.isActive, !current.isActive, activeProfile?.id != profile.id else {
            throw ProfileStoreError.cannotDeleteActive
        }
        let archive = backupArchive
        let moved = try archive.archiveForDeletion(current)
        profiles.removeAll { $0.id == current.id }
        archive.trimHistory(keeping: [current.id: moved])
        notifyChange()
    }

    /// Successful moves disappear from the list. A failed move must leave a
    /// visible, selected row so the user can retry. Never drop an active row.
    @discardableResult
    public func deleteProfiles(ids: [UUID]) -> Set<UUID> {
        let selected = Set(ids)
        let archive = backupArchive
        var moved: [UUID: URL] = [:]
        for profile in profiles where selected.contains(profile.id) && !profile.isActive && activeProfile?.id != profile.id {
            guard !pendingWrites.contains(profile.id) else { continue }
            do {
                moved[profile.id] = try archive.archiveForDeletion(profile)
            } catch {
                logger.error("Profile deletion paused because the archive move failed.")
            }
        }
        if !moved.isEmpty {
            profiles.removeAll { moved[$0.id] != nil }
            archive.trimHistory(keeping: moved)
            notifyChange()
        }
        return Set(moved.keys)
    }

    public func duplicate(profile: Profile) async throws -> Profile {
        let sourceProfile = try await fullProfile(for: profile)
        let newProfile = Profile(
            id: UUID(),
            name: generateUniqueName(baseName: sourceProfile.name),
            entries: sourceProfile.entries,
            isActive: false,
            createdAt: Date(),
            modifiedAt: Date(),
            source: sourceProfile.source,
            colorTag: sourceProfile.colorTag,
            sortOrder: nextSortOrder,
            sourceURLs: sourceProfile.sourceURLs,
            listsUpdatedAt: sourceProfile.listsUpdatedAt
        )

        return try await saveCreatedProfile(newProfile)
    }

    /// "Default" becomes "Default 1", "Default 2", and so on.
    private func generateUniqueName(baseName: String) -> String {
        let cleanBase = baseName
            .replacingOccurrences(of: #" Copy( Copy)*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression)

        let existingNames = Set(profiles.map(\.name))
        var counter = 1
        var candidateName = "\(cleanBase) \(counter)"
        while existingNames.contains(candidateName) {
            counter += 1
            candidateName = "\(cleanBase) \(counter)"
        }
        return candidateName
    }

    /// Keeps the first entry for each address and set of hostnames.
    public func merge(profiles profilesToMerge: [Profile], name: String) async throws -> Profile {
        let safeName = try sanitizedName(name)
        var allEntries: [HostEntry] = []
        for profile in profilesToMerge {
            let fullProfile = try await fullProfile(for: profile)
            allEntries.append(contentsOf: fullProfile.entries)
        }
        let mergedEntries = BlocklistMerge.deduplicated(allEntries, limit: .max)

        let newProfile = Profile(
            id: UUID(),
            name: safeName,
            entries: mergedEntries,
            isActive: false,
            createdAt: Date(),
            modifiedAt: Date(),
            source: .merged(sourceCount: profilesToMerge.count),
            colorTag: .purple,
            sortOrder: nextSortOrder
        )

        return try await saveCreatedProfile(newProfile)
    }

    // MARK: - Reordering

    public func moveProfiles(from source: IndexSet, to destination: Int) async throws {
        profiles.move(fromOffsets: source, toOffset: destination)
        let order = profiles.map(\.id)
        try await oneAtATime {
            for (index, id) in order.enumerated() {
                guard let profile = profiles.first(where: { $0.id == id }), profile.sortOrder != index else { continue }
                var updated = try await fullProfile(for: profile)
                updated.sortOrder = index
                try await save(profile: updated)
            }
        }
    }

    // MARK: - Activation

    /// Call only after the hosts file was written.
    public func markAsActive(profile: Profile) async throws {
        let profile = try await fullProfile(for: profile)

        if let current = activeProfile, current.id != profile.id {
            var deactivated = try await fullProfile(for: current)
            deactivated.isActive = false
            try await save(profile: deactivated)
        }

        var activated = profile
        activated.isActive = true
        try await save(profile: activated)

        orphanedRulesName = nil
        foundProtectionOff = false
        activeProfile = activated
        notifyChange()
    }

    func takeProtectionOffNotice() -> Bool {
        defer { foundProtectionOff = false }
        return foundProtectionOff
    }

    func recordMissingProtection() async throws {
        foundProtectionOff = true
        try await deactivate()
    }

    public func deactivate() async throws {
        orphanedRulesName = nil
        guard let current = activeProfile else { return }

        var deactivated = try await fullProfile(for: current)
        deactivated.isActive = false
        try await save(profile: deactivated)

        activeProfile = nil
        notifyChange()
    }

    // MARK: - One Change at a Time

    /// Runs changes in the order they were asked for. Every change rereads the
    /// profile inside `body`, so a quick second change never saves an old copy
    /// over the first. Not reentrant: `body` must not call this again.
    func oneAtATime<T: Sendable>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        await changeQueue.wait()
        defer { changeQueue.leave() }
        return try await body()
    }

    /// The saved version of a profile, whatever copy the caller still holds.
    func latest(_ profile: Profile) -> Profile {
        profiles.first { $0.id == profile.id } ?? profile
    }

    // MARK: - Entry Management

    private func unlockIfActive(_ profile: Profile) async throws {
        let isActive = profiles.first { $0.id == profile.id }?.isActive ?? profile.isActive
        guard isActive else { return }
        try await ProtectionController.unlock("change the active profile")
    }

    /// The one path for edits: unlock, reread, change, save, apply.
    private func edit(_ profile: Profile, backUpFirst: Bool = false, _ change: @MainActor (inout Profile) throws -> Void) async throws {
        try await unlockIfActive(profile)
        let isActive = try await oneAtATime {
            guard let current = profiles.first(where: { $0.id == profile.id }) else {
                throw ProfileStoreError.profileNotFound
            }
            var updated = try await fullProfile(for: current)
            // A large profile is read from disk; refuse it if either copy moved on.
            guard latest(current).modifiedAt == current.modifiedAt,
                  updated.modifiedAt == current.modifiedAt, updated.isActive == current.isActive else {
                throw ProfileStoreError.saveFailed("The profile changed. Reopen it and try again.")
            }
            try change(&updated)
            if backUpFirst {
                try backUp(current)
            }
            try await save(profile: updated)
            return updated.isActive
        }
        if isActive {
            applyEditsSoon()
        }
    }

    /// Several quick edits share one write to the hosts file.
    private func applyEditsSoon() {
        guard applyActiveProfile != nil else { return }
        needsApply = true
        guard applyTask == nil else { return }
        applyTask = Task { @MainActor in
            while needsApply {
                try? await Task.sleep(for: .milliseconds(400))
                needsApply = false
                await applyEdits()
            }
            applyTask = nil
        }
    }

    private func applyEdits() async {
        guard let applyActiveProfile else { return }
        do {
            applyIssue = try await applyActiveProfile(self)
        } catch {
            let reason = HostsServiceError.actionErrorMessage(for: error, action: "") == nil
                ? "The password prompt was closed."
                : error.localizedDescription
            applyIssue = "Your change is saved, but this Mac isn’t using it yet. \(reason) Turn protection off and on again to apply it."
        }
    }

    /// Tests wait here instead of guessing how long the write takes.
    func waitForAppliedEdits() async {
        await applyTask?.value
    }

    public func clearApplyIssue() {
        applyIssue = nil
    }

    private func entryIndex(_ id: UUID, in profile: Profile) throws -> Int {
        guard let index = profile.entries.firstIndex(where: { $0.id == id }) else {
            throw ProfileStoreError.entryNotFound
        }
        return index
    }

    public func addEntry(_ entry: HostEntry, to profile: Profile) async throws {
        try await edit(profile) { $0.entries.append(entry) }
    }

    public func addEntries(_ entries: [HostEntry], to profile: Profile, maxEntries: Int = BlocklistMerge.maxEntries) async throws {
        try await edit(profile) { $0.entries.append(contentsOf: entries.prefix(maxEntries)) }
    }

    public func removeEntry(_ entry: HostEntry, from profile: Profile) async throws {
        try await edit(profile) { _ = try $0.entries.remove(at: entryIndex(entry.id, in: $0)) }
    }

    /// `original` is the row the person started from. If it has changed since,
    /// the edit is refused instead of replacing the newer one.
    public func updateEntry(_ entry: HostEntry, in profile: Profile, replacing original: HostEntry? = nil) async throws {
        let expected = original ?? profile.entries.first { $0.id == entry.id }
        try await edit(profile) { updated in
            let index = try entryIndex(entry.id, in: updated)
            guard expected == updated.entries[index] else {
                throw ProfileStoreError.saveFailed("This entry changed. Reopen it before editing again.")
            }
            updated.entries[index] = entry
        }
    }

    public func toggleEntry(_ entry: HostEntry, in profile: Profile) async throws {
        try await edit(profile) { try $0.entries[entryIndex(entry.id, in: $0)].isEnabled.toggle() }
    }

    /// One disk write for the whole batch.
    public func bulkUpdateEntries(ids: Set<UUID>, in profile: Profile, update: (inout HostEntry) -> Void) async throws {
        try await edit(profile) { updated in
            for index in updated.entries.indices where ids.contains(updated.entries[index].id) {
                update(&updated.entries[index])
            }
        }
    }

    /// One disk write for the whole batch, after a copy of the profile is kept.
    public func bulkRemoveEntries(ids: Set<UUID>, from profile: Profile) async throws {
        try await edit(profile, backUpFirst: true) { $0.entries.removeAll { ids.contains($0.id) } }
    }

    /// Throws when no copy could be kept; the caller must not go on then.
    func backUp(_ profile: Profile) throws {
        guard backupArchive.backup(profile) else {
            throw ProfileStoreError.backupFailed
        }
    }

    // MARK: - Import/Export

    public func exportProfile(_ profile: Profile) -> String {
        let standard = parser.extractEntries(from: parser.parse(HostsFileText.standardLines.joined(separator: "\n")))
        return parser.merge(profile: profile, systemEntries: systemEntries.isEmpty ? standard : systemEntries)
    }
}

/// A waiting line for changes, first come first served.
@MainActor
private final class ChangeQueue {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the turn straight to the next in line.
    func leave() {
        if waiting.isEmpty {
            isBusy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
