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

    public static let shared = ProfileStore()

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
        guard url.lastPathComponent == "isolated-hosts",
              folder[.type] as? FileAttributeType == .typeDirectory,
              file[.type] as? FileAttributeType == .typeRegular,
              file[.referenceCount] as? Int == 1,
              (file[.size] as? Int64 ?? .max) <= 25 * 1024 * 1024,
              url.resolvingSymlinksInPath().lastPathComponent == "isolated-hosts"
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
    private let maxSystemHostsBytes: Int64 = 25 * 1024 * 1024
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
        systemHostsURL = fixture?.appendingPathComponent("isolated-hosts") ?? URL(fileURLWithPath: "/etc/hosts")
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

        do {
            logger.debug(" Creating profiles directory...")
            try createProfilesDirectoryIfNeeded(reload: true)

            logger.debug("Loading system hosts...")
            try await loadSystemHosts()
            let sysCount = systemEntries.count
            logger.debug("System hosts loaded: \(sysCount) entries")

            logger.debug("Loading profiles...")
            try await loadProfiles()
            let profCount = profiles.count
            logger.debug("Loaded \(profCount) profiles")

            if profiles.isEmpty {
                logger.debug(" First run - checking for existing user hosts entries...")
                try await migrateExistingSystemHosts()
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

            let essentialsProfile = ProfilePreset.essentials.createProfile(with: entries)
            _ = try await saveCreatedProfile(essentialsProfile)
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

    private func loadEssentialsEntries() async throws -> [HostEntry] {
        if let fixtureEssentials { return fixtureEssentials }
        let local = try await PresetManager.shared.loadEntries(for: .essentials, allowNetworkFetch: false)
        if !local.isEmpty {
            return local
        }
        return try await PresetManager.shared.loadEntries(for: .essentials, allowNetworkFetch: true)
    }

    public func createProfile(from preset: ProfilePreset) async throws {
        logger.debug("Creating profile from preset: \(preset.displayName)")

        let entries = try await PresetManager.shared.loadEntries(for: preset)
        let profile = preset.createProfile(with: entries)

        _ = try await saveCreatedProfile(profile)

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

    private func loadSystemHosts() async throws {
        let url = systemHostsURL
        let parser = parser
        try validateSystemHostsSize()

        // Only parse the system entries header, not the full 200K+ line hosts file.
        // System entries (localhost, broadcasthost) appear before the "# ---- Profile:" marker.
        let entries = try await Task.detached(priority: .userInitiated) {
            let content = try String(contentsOf: url, encoding: .utf8)

            let headerContent: String = if let markerRange = content.range(of: "# ---- Profile:") {
                String(content[content.startIndex ..< markerRange.lowerBound])
            } else {
                content
            }

            let lines = parser.parse(headerContent)
            let allEntries = parser.extractEntries(from: lines)
            return parser.extractSystemEntries(from: allEntries)
        }.value

        systemEntries = entries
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
        let loadedProfiles = try await directoryLoader.load { recovered in
            try await self.persist(recovered, creating: true)
        }

        profiles = loadedProfiles.sorted { $0.sortOrder < $1.sortOrder || ($0.sortOrder == $1.sortOrder && $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending) }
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

    /// Migrate existing user entries from /etc/hosts on first run
    /// Creates an "Existing Entries" profile if any non-system entries are found
    private func migrateExistingSystemHosts() async throws {
        let url = systemHostsURL
        let parser = parser
        try validateSystemHostsSize()

        let userEntries = try await Task.detached(priority: .userInitiated) {
            let content = try String(contentsOf: url, encoding: .utf8)
            let lines = parser.parse(content)
            let allEntries = parser.extractEntries(from: lines)
            return parser.extractUserEntries(from: allEntries)
        }.value

        guard !userEntries.isEmpty else {
            logger.debug(" No user entries found in /etc/hosts, skipping migration")
            return
        }

        logger.debug(" Found \(userEntries.count) user entries in /etc/hosts, creating backup profile...")

        let backupProfile = Profile(
            name: "Existing Entries",
            entries: userEntries,
            isActive: false,
            source: .system,
            colorTag: .gray,
            sortOrder: 0
        )

        _ = try await saveCreatedProfile(backupProfile)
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

    /// Keeps the first entry for each set of hostnames.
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
        for (index, profile) in profiles.enumerated() {
            if profile.sortOrder != index {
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

        activeProfile = activated
        notifyChange()
    }

    public func deactivate() async throws {
        guard let current = activeProfile else { return }

        var deactivated = try await fullProfile(for: current)
        deactivated.isActive = false
        try await save(profile: deactivated)

        activeProfile = nil
        notifyChange()
    }

    // MARK: - Entry Management

    /// Edits to the active profile are applied by the next list update, so
    /// the protection lock covers them too.
    private func unlockIfActive(_ profile: Profile) async throws {
        let isActive = profiles.first { $0.id == profile.id }?.isActive ?? profile.isActive
        guard isActive else { return }
        try await ProtectionController.unlock("change the active profile")
    }

    /// The sheet can outlive its profile snapshot. Re-read the current summary
    /// after authorization and reject a second change while hydrating a large list.
    private func editableProfile(_ profile: Profile) async throws -> Profile {
        try await unlockIfActive(profile)
        guard let summary = profiles.first(where: { $0.id == profile.id }) else {
            throw ProfileStoreError.profileNotFound
        }
        let current = try await fullProfile(for: summary)
        guard profiles.first(where: { $0.id == profile.id })?.modifiedAt == summary.modifiedAt,
              current.modifiedAt == summary.modifiedAt, current.isActive == summary.isActive else {
            throw ProfileStoreError.saveFailed("The profile changed. Reopen it and try again.")
        }
        return current
    }

    private func entryIndex(_ id: UUID, in profile: Profile) throws -> Int {
        guard let index = profile.entries.firstIndex(where: { $0.id == id }) else {
            throw ProfileStoreError.saveFailed("This entry no longer exists. Reopen the list to see the latest version.")
        }
        return index
    }

    public func addEntry(_ entry: HostEntry, to profile: Profile) async throws {
        var updated = try await editableProfile(profile)
        updated.entries.append(entry)
        try await save(profile: updated)
    }

    public func addEntries(_ entries: [HostEntry], to profile: Profile, maxEntries: Int = BlocklistMerge.maxEntries) async throws {
        var updated = try await editableProfile(profile)
        updated.entries.append(contentsOf: entries.prefix(maxEntries))
        try await save(profile: updated)
    }

    public func removeEntry(_ entry: HostEntry, from profile: Profile) async throws {
        var updated = try await editableProfile(profile)
        let index = try entryIndex(entry.id, in: updated)
        updated.entries.remove(at: index)
        try await save(profile: updated)
    }

    public func updateEntry(_ entry: HostEntry, in profile: Profile, replacing original: HostEntry? = nil) async throws {
        var updated = try await editableProfile(profile)
        let index = try entryIndex(entry.id, in: updated)
        let expected = original ?? profile.entries.first { $0.id == entry.id }
        guard expected == updated.entries[index] else {
            throw ProfileStoreError.saveFailed("This entry changed. Reopen it before editing again.")
        }
        updated.entries[index] = entry
        try await save(profile: updated)
    }

    public func toggleEntry(_ entry: HostEntry, in profile: Profile) async throws {
        var updated = try await editableProfile(profile)
        let index = try entryIndex(entry.id, in: updated)
        updated.entries[index].isEnabled.toggle()
        try await save(profile: updated)
    }

    /// One disk write for the whole batch.
    public func bulkUpdateEntries(ids: Set<UUID>, in profile: Profile, update: (inout HostEntry) -> Void) async throws {
        var updated = try await editableProfile(profile)
        for i in updated.entries.indices {
            if ids.contains(updated.entries[i].id) {
                update(&updated.entries[i])
            }
        }

        try await save(profile: updated)
    }

    /// One disk write for the whole batch.
    public func bulkRemoveEntries(ids: Set<UUID>, from profile: Profile) async throws {
        var updated = try await editableProfile(profile)
        updated.entries.removeAll { ids.contains($0.id) }
        try await save(profile: updated)
    }

    // MARK: - Import/Export

    public func exportProfile(_ profile: Profile) -> String {
        parser.merge(profile: profile, systemEntries: systemEntries)
    }

    private func validateSystemHostsSize() throws {
        if systemHostsURL.lastPathComponent == "isolated-hosts" {
            try Self.validateFixtureHosts(systemHostsURL)
        }
        let attributes = try fileManager.attributesOfItem(atPath: systemHostsURL.path)
        let size = attributes[.size] as? Int64 ?? 0
        guard size <= maxSystemHostsBytes else {
            throw ProfileStoreError.loadFailed("/etc/hosts is too large to import automatically")
        }
    }
}
