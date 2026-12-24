import Foundation
@testable import SaneHostsFeature
import Testing

@Suite("Profile Store Large Profile Tests", .serialized)
struct ProfileStoreLargeProfileTests {
    private static let largeProfileID = UUID(uuidString: "17D792BC-843A-4A07-912A-54DE79F2DF22")!
    private static let alternateProfileID = UUID(uuidString: "BDB7C9C8-10EF-4072-AE89-937C68F1EC95")!
    private static let baselineProfileID = UUID(uuidString: "F84F947E-1DD8-4F82-AC87-B9557C68A032")!

    @Test("New profile color survives save and reload", arguments: ProfileColor.allCases)
    @MainActor
    func createdProfileRetainsSelectedColor(color: ProfileColor) async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let created = try await store.create(name: "Color choice", colorTag: color)
        #expect(created.colorTag == color)
        let persisted = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: fixture.profileURL(for: created.id)))
        #expect(persisted.colorTag == color)

        let reloaded = fixture.makeStore()
        await reloaded.load()
        #expect(reloaded.profiles.first(where: { $0.id == created.id })?.colorTag == color)
        #expect(try String(contentsOf: fixture.systemHostsURL, encoding: .utf8) == "127.0.0.1 localhost\n::1 localhost\n")
    }

    @Test("Profile creation preserves default and template colors without an explicit choice")
    @MainActor
    func createdProfilePreservesDefaultColors() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let plain = try await store.create(name: "Plain")
        #expect(plain.colorTag == .gray)
        for template in ProfileTemplate.allCases {
            let profile = try await store.create(name: template.name, from: template)
            #expect(profile.colorTag == template.colorTag)
        }
    }

    @Test("Concurrent loads share one first-run initialization")
    @MainActor
    func concurrentLoadsShareOneFirstRunInitialization() async throws {
        let userHosts = (0 ..< 2000)
            .map { "0.0.0.0 proof-\($0).invalid" }
            .joined(separator: "\n")
        let fixture = try StorageFixture(systemHostsContent: "127.0.0.1 localhost\n\(userHosts)\n")
        defer { fixture.remove() }

        let store = fixture.makeStore()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 2 {
                group.addTask { await store.load() }
            }
        }

        #expect(store.profiles.filter { $0.name == "Existing Entries" }.count == 1)
        #expect(store.profiles.filter { $0.name == "Essentials" }.count == 1)
        #expect(Set(store.profiles.map(\.id)).count == 2)
        let persistedProfiles = try fixture.fileManager.contentsOfDirectory(
            at: fixture.profilesURL,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "json" }
        #expect(persistedProfiles.count == 2)
    }

    @Test("Large profiles keep filename identity whether entries come before or after ID", arguments: [false, true])
    @MainActor
    func largeProfileIdentityIsStableAcrossReloads(idBeforeEntries: Bool) async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }

        let original = Self.largeProfile(id: Self.largeProfileID, name: "Essentials", sortOrder: 0)
        let payload = try Self.encodedProfile(original, idBeforeEntries: idBeforeEntries)
        #expect(payload.count > 2 * 1024 * 1024)
        try fixture.write(payload, profileID: original.id)

        let firstStore = fixture.makeStore()
        await firstStore.load()
        let firstSummary = try #require(firstStore.profiles.first(where: { $0.id == original.id }))
        #expect(firstSummary.hasPartialEntries)
        #expect(firstSummary.entries.first?.id == original.entries.first?.id)
        #expect(firstSummary.id != firstSummary.entries.first?.id)

        let firstHydration = try await firstStore.fullProfile(for: firstSummary)
        #expect(firstHydration.id == original.id)
        #expect(firstHydration.entries.count == original.entries.count)

        let reloadedStore = fixture.makeStore()
        await reloadedStore.load()
        let reloadedSummary = try #require(reloadedStore.profiles.first(where: { $0.id == original.id }))
        let reloadedFullProfile = try await reloadedStore.fullProfile(for: reloadedSummary)
        #expect(reloadedSummary.id == original.id)
        #expect(reloadedFullProfile.entries == original.entries)
    }

    @Test("Missing or mismatched top-level identity is quarantined without data loss", arguments: [false, true])
    @MainActor
    func invalidTopLevelIdentityFailsSafely(missingIdentity: Bool) async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }

        let baseline = Profile(
            id: Self.baselineProfileID,
            name: "Essentials",
            entries: [Self.entry(at: 90000)],
            createdAt: Self.fixedDate,
            modifiedAt: Self.fixedDate
        )
        try fixture.write(Self.encodedProfile(baseline), profileID: baseline.id)

        let large = Self.largeProfile(id: Self.largeProfileID, name: "Invalid", sortOrder: 1)
        let invalidPayload = try Self.payloadWithInvalidIdentity(
            for: large,
            missingIdentity: missingIdentity
        )
        #expect(invalidPayload.count > 2 * 1024 * 1024)
        try fixture.write(invalidPayload, profileID: large.id)

        let store = fixture.makeStore()
        await store.load()

        #expect(store.profiles.map(\.id) == [baseline.id])
        #expect(!fixture.fileManager.fileExists(atPath: fixture.profileURL(for: large.id).path))
        let quarantinedURL = fixture.backupsURL.appendingPathComponent("CORRUPTED_\(large.id.uuidString).json")
        #expect(try Data(contentsOf: quarantinedURL) == invalidPayload)
    }

    @Test("Hydration rejects identity changes and leaves the backing file untouched", arguments: [false, true])
    @MainActor
    func hydrationValidatesFullPayloadIdentity(missingIdentity: Bool) async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }

        let original = Self.largeProfile(id: Self.largeProfileID, name: "Essentials", sortOrder: 0)
        try fixture.write(Self.encodedProfile(original), profileID: original.id)

        let store = fixture.makeStore()
        await store.load()
        let summary = try #require(store.profiles.first(where: { $0.id == original.id }))
        #expect(summary.hasPartialEntries)

        let invalidPayload = try Self.payloadWithInvalidIdentity(
            for: original,
            missingIdentity: missingIdentity
        )
        try invalidPayload.write(to: fixture.profileURL(for: original.id), options: .atomic)

        do {
            _ = try await store.fullProfile(for: summary)
            Issue.record("Hydration accepted a missing or mismatched profile identity")
        } catch {
            #expect(error.localizedDescription.isEmpty == false)
        }
        #expect(try Data(contentsOf: fixture.profileURL(for: original.id)) == invalidPayload)
    }

    @Test("Hydration failures are recorded for diagnostics and cleared by the next success")
    @MainActor
    func hydrationFailureIsRecordedForDiagnostics() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }

        let original = Self.largeProfile(id: Self.largeProfileID, name: "Essentials", sortOrder: 0)
        let validPayload = try Self.encodedProfile(original)
        try fixture.write(validPayload, profileID: original.id)

        let store = fixture.makeStore()
        await store.load()
        let summary = try #require(store.profiles.first(where: { $0.id == original.id }))
        #expect(summary.hasPartialEntries)
        #expect(store.lastHydrationIssue == nil)

        let invalidPayload = try Self.payloadWithInvalidIdentity(for: original, missingIdentity: false)
        try invalidPayload.write(to: fixture.profileURL(for: original.id), options: .atomic)

        do {
            _ = try await store.fullProfile(for: summary)
            Issue.record("Hydration accepted a mismatched profile identity")
        } catch {
            // Expected.
        }
        let issue = try #require(store.lastHydrationIssue)
        #expect(issue.contains("Essentials"))

        try validPayload.write(to: fixture.profileURL(for: original.id), options: .atomic)
        let hydrated = try await store.fullProfile(for: summary)
        #expect(hydrated.entries == original.entries)
        #expect(store.lastHydrationIssue == nil)
    }

    @Test("Reordering hydrates summaries and preserves every large-profile entry")
    @MainActor
    func reorderPreservesFullLargeProfile() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }

        let large = Self.largeProfile(id: Self.largeProfileID, name: "Essentials", sortOrder: 0)
        let other = Profile(
            id: Self.alternateProfileID,
            name: "Other",
            entries: [Self.entry(at: 90001)],
            createdAt: Self.fixedDate,
            modifiedAt: Self.fixedDate,
            sortOrder: 1
        )
        let originalPayload = try Self.encodedProfile(large)
        #expect(originalPayload.count > 2 * 1024 * 1024)
        try fixture.write(originalPayload, profileID: large.id)
        try fixture.write(Self.encodedProfile(other), profileID: other.id)

        let store = fixture.makeStore()
        await store.load()
        let summary = try #require(store.profiles.first(where: { $0.id == large.id }))
        #expect(summary.hasPartialEntries)

        do {
            try await store.save(profile: summary)
            Issue.record("A partial large-profile summary was allowed to overwrite its backing file")
        } catch let error as ProfileStoreError {
            if case .partialProfileRequiresHydration = error {
                // Expected.
            } else {
                Issue.record("Unexpected partial-save error: \(error)")
            }
        }
        #expect(try Data(contentsOf: fixture.profileURL(for: large.id)) == originalPayload)

        try await store.moveProfiles(from: IndexSet(integer: 0), to: 2)

        let persisted = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: fixture.profileURL(for: large.id)))
        #expect(persisted.id == large.id)
        #expect(persisted.sortOrder == 1)
        #expect(persisted.entries == large.entries)

        let reloadedStore = fixture.makeStore()
        await reloadedStore.load()
        let reloadedSummary = try #require(reloadedStore.profiles.first(where: { $0.id == large.id }))
        let reloadedFullProfile = try await reloadedStore.fullProfile(for: reloadedSummary)
        #expect(reloadedFullProfile.entries == large.entries)
    }

    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private static func largeProfile(id: UUID, name: String, sortOrder: Int) -> Profile {
        Profile(
            id: id,
            name: name,
            entries: (0 ..< 15000).map { entry(at: $0) },
            createdAt: fixedDate,
            modifiedAt: fixedDate,
            colorTag: .blue,
            sortOrder: sortOrder
        )
    }

    private static func entry(at index: Int) -> HostEntry {
        let suffix = String(format: "%012llX", Int64(index + 1))
        return HostEntry(
            id: UUID(uuidString: "00000000-0000-0000-0000-\(suffix)")!,
            ipAddress: "0.0.0.0",
            hostnames: ["entry-\(index).example.test"],
            comment: String(repeating: "x", count: 64),
            isEnabled: index.isMultiple(of: 10) == false,
            lineNumber: index + 1
        )
    }

    private static func encodedProfile(_ profile: Profile, idBeforeEntries: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(profile)
        guard idBeforeEntries else { return encoded }

        let idValue = try #require(String(data: encoder.encode(profile.id), encoding: .utf8))
        let json = try #require(String(data: encoded, encoding: .utf8))
        let idMember = ",\"id\":\(idValue)"
        let jsonWithoutID = json.replacingOccurrences(of: idMember, with: "")
        #expect(jsonWithoutID != json)
        return Data("{\"id\":\(idValue),\(jsonWithoutID.dropFirst())".utf8)
    }

    private static func payloadWithInvalidIdentity(for profile: Profile, missingIdentity: Bool) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(profile)
        let json = try #require(String(data: encoded, encoding: .utf8))
        let profileIDValue = try #require(String(data: encoder.encode(profile.id), encoding: .utf8))
        let idMember = ",\"id\":\(profileIDValue)"
        let replacement: String
        if missingIdentity {
            replacement = ""
        } else {
            let alternateIDValue = try #require(String(data: encoder.encode(alternateProfileID), encoding: .utf8))
            replacement = ",\"id\":\(alternateIDValue)"
        }
        let invalidJSON = json.replacingOccurrences(of: idMember, with: replacement)
        #expect(invalidJSON != json)
        return Data(invalidJSON.utf8)
    }
}

private struct StorageFixture {
    let fileManager = FileManager.default
    let rootURL: URL
    let profilesURL: URL
    let backupsURL: URL
    let systemHostsURL: URL

    init(systemHostsContent: String = "127.0.0.1 localhost\n::1 localhost\n") throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaneHosts-ProfileStoreTests-\(UUID().uuidString)", isDirectory: true)
        rootURL = root
        profilesURL = root.appendingPathComponent("Profiles", isDirectory: true)
        backupsURL = root.appendingPathComponent("Backups", isDirectory: true)
        systemHostsURL = root.appendingPathComponent("hosts")
        try FileManager.default.createDirectory(at: profilesURL, withIntermediateDirectories: true)
        try systemHostsContent.write(to: systemHostsURL, atomically: true, encoding: .utf8)
    }

    @MainActor
    func makeStore() -> ProfileStore {
        ProfileStore(
            storageRootURL: rootURL, systemHostsURL: systemHostsURL,
            fixtureEssentials: [HostEntry(ipAddress: "0.0.0.0", hostnames: ["essential.invalid"])]
        )
    }

    func profileURL(for id: UUID) -> URL {
        profilesURL.appendingPathComponent("\(id.uuidString).json")
    }

    func write(_ data: Data, profileID: UUID) throws {
        try data.write(to: profileURL(for: profileID), options: .atomic)
    }

    func remove() {
        try? fileManager.removeItem(at: rootURL)
    }
}

@Suite("Profile archive safety", .serialized)
@MainActor
struct ProfileArchiveTests {
    @Test("Editing an older row keeps entries added since the sheet was opened")
    func preserveConcurrentEntries() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let empty = try await store.create(name: "Separate edits")
        let first = HostEntry(ipAddress: "0.0.0.0", hostnames: ["first.invalid"])
        let next = HostEntry(ipAddress: "127.0.0.1", hostnames: ["later.invalid"])
        try await store.addEntry(first, to: empty)
        let original = try #require(store.profiles.first)
        try await store.addEntry(next, to: original)
        var edited = first
        edited.comment = "Edited from the original sheet"
        try await store.updateEntry(edited, in: original)
        let file = fixture.profileURL(for: original.id)
        let current = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: file))
        #expect(current.entries.map(\.id) == [first.id, next.id])
        #expect(current.entries.first?.comment == edited.comment)
        try await store.toggleEntry(first, in: original)
        #expect(store.profiles.first?.entries.first?.comment == edited.comment)
        #expect(store.profiles.first?.entries.first?.isEnabled == false)
        try await store.removeEntry(first, from: original)
        #expect(store.profiles.first?.entries.map(\.id) == [next.id])
    }

    @Test("A stale sheet cannot overwrite a newer edit of the same row")
    func refuseConflictingEntry() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let empty = try await store.create(name: "Same row")
        let entry = HostEntry(ipAddress: "0.0.0.0", hostnames: ["shared.invalid"])
        try await store.addEntry(entry, to: empty)
        let snapshot = try #require(store.profiles.first)
        var newer = entry
        newer.comment = "Keep this"
        try await store.updateEntry(newer, in: snapshot)
        var older = entry
        older.ipAddress = "127.0.0.1"
        let latest = try #require(store.profiles.first)
        let file = fixture.profileURL(for: latest.id)
        let data = try Data(contentsOf: file)
        await #expect(throws: (any Error).self) { try await store.updateEntry(older, in: snapshot) }
        await #expect(throws: (any Error).self) { try await store.updateEntry(older, in: latest, replacing: entry) }
        #expect(store.profiles.first?.entries.first == newer)
        #expect(try Data(contentsOf: file) == data)
    }

    @Test("Saving an entry removed in another window cannot bring it back")
    func deletedEntryRemainsDeleted() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Removed")
        let entry = HostEntry(ipAddress: "0.0.0.0", hostnames: ["gone.invalid"])
        try await store.addEntry(entry, to: row)
        let snapshot = try #require(store.profiles.first)
        try await store.removeEntry(entry, from: snapshot)
        let file = fixture.profileURL(for: row.id)
        let original = try Data(contentsOf: file)
        await #expect(throws: (any Error).self) { try await store.updateEntry(entry, in: snapshot) }
        await #expect(throws: (any Error).self) { try await store.toggleEntry(entry, in: snapshot) }
        #expect(try Data(contentsOf: file) == original)
        #expect(store.profiles.first?.entries.isEmpty == true)
    }

    @Test("A warm store rechecks folders before publishing a new file")
    func warmStorageReplacement() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Original")
        let elsewhere = fixture.rootURL.appendingPathComponent("prior", isDirectory: true)
        try fixture.fileManager.moveItem(at: fixture.profilesURL, to: elsewhere)
        try fixture.fileManager.createSymbolicLink(at: fixture.profilesURL, withDestinationURL: elsewhere)
        await #expect(throws: (any Error).self) { _ = try await store.create(name: "Rejected") }
        #expect(store.profiles.map(\.id) == [row.id])
        #expect(try fixture.fileManager.contentsOfDirectory(atPath: elsewhere.path) == [row.id.uuidString + ".json"])
    }

    @Test("A conflicting create or save leaves the newer file untouched and no staging files")
    func conflictingSaves() throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        try fixture.fileManager.createDirectory(at: fixture.backupsURL, withIntermediateDirectories: false)
        let archive = ProfileBackupArchive(profilesDirectoryURL: fixture.profilesURL,
                                           backupsDirectoryURL: fixture.backupsURL, maxBackupsPerProfile: 3)
        try archive.protectStoragePermissions()
        let id = UUID()
        let url = fixture.profileURL(for: id)
        try archive.write(Data("one".utf8), id: id, replacing: nil)
        let stamp = try archive.stamp(url)
        let newer = Data("newer".utf8)
        try archive.write(newer, id: id, replacing: stamp)
        #expect(throws: (any Error).self) { try archive.write(Data(), id: id, replacing: nil) }
        #expect(throws: (any Error).self) { try archive.write(Data(), id: id, replacing: stamp) }
        #expect(try Data(contentsOf: url) == newer)
        #expect(try fixture.fileManager.contentsOfDirectory(atPath: fixture.profilesURL.path) == [url.lastPathComponent])
        #expect(try fixture.fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test("Recovery preserves corrupt bytes, including a second corruption of the same profile")
    func recoverWithoutOverwritingOriginals() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Archive")
        try await store.delete(profile: row)
        let failures = [Data("damaged one".utf8), Data("damaged two".utf8)]
        for damage in failures {
            try fixture.write(damage, profileID: row.id)
            await store.load()
            #expect(store.error == nil)
            #expect(store.profiles.contains { $0.id == row.id && $0.name == "Archive" })
            let bytes = try Data(contentsOf: fixture.profileURL(for: row.id))
            #expect(try JSONDecoder().decode(Profile.self, from: bytes).id == row.id)
        }
        let files = try fixture.fileManager.contentsOfDirectory(at: fixture.backupsURL, includingPropertiesForKeys: nil)
        let retained = try files.filter { $0.lastPathComponent.hasPrefix("CORRUPTED_") }.map { try Data(contentsOf: $0) }
        #expect(Set(retained) == Set(failures))
    }

    @Test("A late update cannot recreate a deleted profile")
    func rejectRemovedRow() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Delete")
        try await store.delete(profile: row)
        await #expect(throws: (any Error).self) { try await store.save(profile: row) }
        #expect(!fixture.fileManager.fileExists(atPath: fixture.profileURL(for: row.id).path))
    }

    @Test("A link never supplies profiles or changes the target's permissions")
    func linkedProfile() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let row = Profile(name: "Outside")
        let file = fixture.rootURL.appendingPathComponent("outside.json")
        let original = try JSONEncoder().encode(row)
        try original.write(to: file)
        try fixture.fileManager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let link = fixture.profileURL(for: row.id)
        try fixture.fileManager.createSymbolicLink(at: link, withDestinationURL: file)
        let store = fixture.makeStore()
        await store.load()
        #expect(!store.profiles.contains { $0.id == row.id })
        #expect(try Data(contentsOf: file) == original)
        #expect(try fixture.fileManager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o640)
        #expect(try fixture.fileManager.destinationOfSymbolicLink(atPath: link.path) == file.path)
    }

    @Test("A linked storage root cannot create folders outside the fixture")
    func linkedStorageRoot() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let target = fixture.rootURL.appendingPathComponent("unrelated", isDirectory: true)
        let link = fixture.rootURL.appendingPathComponent("fixture-home", isDirectory: true)
        try fixture.fileManager.createDirectory(at: target, withIntermediateDirectories: false)
        try fixture.fileManager.createSymbolicLink(at: link, withDestinationURL: target)
        let store = ProfileStore(storageRootURL: link, systemHostsURL: fixture.systemHostsURL, fixtureEssentials: [])
        await #expect(throws: (any Error).self) { _ = try await store.create(name: "Must fail") }
        #expect(try fixture.fileManager.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test("After loading an existing library, new profiles and old backups are private")
    func createWithPriorHistory() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let files = fixture.fileManager
        try files.createDirectory(at: fixture.backupsURL, withIntermediateDirectories: false)
        for index in 0..<96 {
            let row = Profile(name: "Prior \(index)")
            let path = fixture.backupsURL.appendingPathComponent("\(row.id.uuidString)_2026-12-01T00-00-00Z.json")
            try JSONEncoder().encode(row).write(to: path)
            try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: path.path)
        }
        let store = fixture.makeStore()
        await store.load()
        let start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<24 {
            _ = try await store.create(name: "New \(index)")
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("SANEHOSTS_CREATE_24_NS=\(elapsed)")
        #expect(store.profiles.count == 25)
        for directory in [fixture.profilesURL, fixture.backupsURL] {
            #expect(try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700)
            for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                #expect(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
                _ = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: file))
            }
        }
    }

    @Test("A failed backup keeps the file and its row")
    func failedBackupDoesNotDelete() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Keep")
        let original = try Data(contentsOf: fixture.profileURL(for: row.id))
        try fixture.fileManager.removeItem(at: fixture.backupsURL)
        try Data([7]).write(to: fixture.backupsURL, options: .withoutOverwriting)
        await #expect(throws: (any Error).self) { try await store.delete(profile: row) }
        #expect(store.profiles.contains { $0.id == row.id })
        #expect((try? Data(contentsOf: fixture.profileURL(for: row.id))) == original)
        #expect(try Data(contentsOf: fixture.backupsURL) == Data([7]))
    }

    @Test("A missing file is not reported as a successful batch deletion")
    func partialDeletionKeepsFailedSelection() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let missing = try await store.create(name: "Missing")
        let present = try await store.create(name: "Present")
        let original = try Data(contentsOf: fixture.profileURL(for: present.id))
        try fixture.fileManager.removeItem(at: fixture.profileURL(for: missing.id))
        let deleted = store.deleteProfiles(ids: [present.id, missing.id, present.id])
        #expect(deleted == [present.id])
        #expect(store.profiles.map(\.id) == [missing.id])
        let copies = try fixture.fileManager.contentsOfDirectory(at: fixture.backupsURL, includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: #require(copies.first)) == original)
    }

    @Test("A stale selection cannot delete a newly active profile")
    func activeAlwaysWins() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let stale = try await store.create(name: "Active")
        try await store.markAsActive(profile: stale)
        await #expect(throws: ProfileStoreError.self) { try await store.delete(profile: stale) }
        #expect(store.activeProfile?.id == stale.id)
        #expect(store.profiles.first?.isActive == true)
        #expect(fixture.fileManager.fileExists(atPath: fixture.profileURL(for: stale.id).path))
    }

    @Test("Backup cleanup leaves unrelated files and directories untouched")
    func unrelatedPathsArePreserved() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Archive")
        let unrelated = (0..<5).map { fixture.backupsURL.appendingPathComponent("\(row.id.uuidString)_notes-\($0)") }
        for item in unrelated {
            try fixture.fileManager.createDirectory(at: item, withIntermediateDirectories: false)
            try Data([7]).write(to: item.appendingPathComponent("keep"))
        }
        try await store.delete(profile: row)
        #expect(unrelated.allSatisfy { fixture.fileManager.fileExists(atPath: $0.appendingPathComponent("keep").path) })
    }

    @Test("Multiple same-second deletions retain three recent complete backups")
    func archiveHistory() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Essentials")
        for index in 1...5 {
            var changed = row
            changed.entries = [HostEntry(ipAddress: "0.0.0.0", hostnames: ["case-\(index).invalid"])]
            try await fixture.writeAndReload(changed, in: store)
            try await store.delete(profile: changed)
        }
        let files = try fixture.fileManager.contentsOfDirectory(at: fixture.backupsURL, includingPropertiesForKeys: nil)
        #expect(files.count == 3)
        let copies = try files.map { try JSONDecoder().decode(Profile.self, from: Data(contentsOf: $0)) }
        #expect(Set(copies.compactMap { $0.entries.first?.hostnames.first }) == ["case-3.invalid", "case-4.invalid", "case-5.invalid"])
        let archive = ProfileBackupArchive(profilesDirectoryURL: fixture.profilesURL, backupsDirectoryURL: fixture.backupsURL, maxBackupsPerProfile: 3)
        #expect(archive.recover(id: row.id)?.entries.first?.hostnames.first == "case-5.invalid")
    }

    @Test("Recover legacy timestamps and leave unmatched or linked files alone")
    func legacyAndLinks() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let row = try await store.create(name: "Current")
        let archive = ProfileBackupArchive(
            profilesDirectoryURL: fixture.profilesURL, backupsDirectoryURL: fixture.backupsURL,
            maxBackupsPerProfile: 3
        )
        let old = Profile(id: row.id, name: "Legacy")
        let legacy = fixture.backupsURL.appendingPathComponent("\(row.id.uuidString)_2025-02-01T03-04-05Z.json")
        try JSONEncoder().encode(old).write(to: legacy)
        #expect(archive.recover(id: row.id)?.name == "Legacy")
        let alias = fixture.backupsURL.appendingPathComponent("\(row.id.uuidString)_2025-03-01T04-05-06Z.json")
        try fixture.fileManager.createSymbolicLink(at: alias, withDestinationURL: fixture.profileURL(for: row.id))
        #expect(archive.recover(id: row.id)?.name == "Legacy")
        try await store.delete(profile: row)
        #expect(archive.recover(id: row.id)?.name == row.name)
        #expect((try fixture.fileManager.attributesOfItem(atPath: alias.path)[.type] as? FileAttributeType) == .typeSymbolicLink)
    }

    @Test("A replaced file cannot be moved by an obsolete selection")
    func wrongIDIsUnchanged() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        let old = try await store.create(name: "Old")
        let replacement = try JSONEncoder().encode(Profile(name: "Replacement"))
        try fixture.write(replacement, profileID: old.id)
        await #expect(throws: ProfileStoreError.self) { try await store.delete(profile: old) }
        #expect(try Data(contentsOf: fixture.profileURL(for: old.id)) == replacement)
        #expect(store.profiles.map(\.id) == [old.id])
    }

    @Test("Bulk deletion archives every selected profile once")
    func archiveBatch() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let store = fixture.makeStore()
        for index in 0..<64 {
            let row = Profile(name: index == 0 ? "Essentials" : "Profile \(index)", entries: [
                HostEntry(ipAddress: "0.0.0.0", hostnames: ["item-\(index).invalid"])
            ])
            try fixture.write(JSONEncoder().encode(row), profileID: row.id)
        }
        await store.load()
        let ids = store.profiles.map(\.id)
        #expect(ids.count == 64)
        let start = DispatchTime.now().uptimeNanoseconds
        store.deleteProfiles(ids: ids)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("SANEHOSTS_ARCHIVE_64_NS=\(elapsed)")
        #expect(store.profiles.isEmpty)
        let copies = try fixture.fileManager.contentsOfDirectory(at: fixture.backupsURL, includingPropertiesForKeys: nil)
        #expect(copies.count == 64)
        let restored = try copies.map { try JSONDecoder().decode(Profile.self, from: Data(contentsOf: $0)) }
        #expect(Set(restored.map(\.id)) == Set(ids))
    }
}

private extension StorageFixture {
    @MainActor
    func writeAndReload(_ row: Profile, in store: ProfileStore) async throws {
        try write(JSONEncoder().encode(row), profileID: row.id)
        await store.load()
        #expect(store.profiles.contains { $0.id == row.id })
    }
}

struct ProfileStoreFixtureIsolationTests {
    @Test("An isolated activation and deactivation use only the supplied file")
    @MainActor
    func fixtureRoundTrip() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let url = fixture.rootURL.appendingPathComponent("isolated-hosts")
        try Data("127.0.0.1 localhost\n::1 localhost\n".utf8).write(to: url, options: .withoutOverwriting)
        let service = HostsService(fixtureRoot: fixture.rootURL)
        let profile = Profile(name: "Exercise", entries: [
            HostEntry(ipAddress: "0.0.0.0", hostnames: ["blocked.invalid"])
        ])
        let warning = try await service.activateProfile(profile, allowlist: HostAllowlist(), interactive: false)
        #expect(warning == nil)
        let active = try String(contentsOf: url, encoding: .utf8)
        #expect(active.contains("blocked.invalid"))
        #expect(active.contains("localhost"))
        // An address that is not an address never reaches the file, refused or dropped.
        let bad = Profile(name: "Bad", entries: [HostEntry(ipAddress: "999.0.0.1", hostnames: ["bad.invalid"])])
        _ = try? await service.activateProfile(bad, interactive: false)
        let afterBad = try String(contentsOf: url, encoding: .utf8)
        #expect(!afterBad.contains("999.0.0.1") && afterBad.contains("localhost"))
        let result = try await service.deactivateProfile()
        #expect(result == nil)
        let restored = try String(contentsOf: url, encoding: .utf8)
        #expect(!restored.contains("blocked.invalid"))
        #expect(restored.contains("localhost"))
    }

    @Test("Missing and linked fixture files never switch to the privileged path")
    @MainActor
    func badFixtureIsRejected() async throws {
        let fixture = try StorageFixture()
        defer { fixture.remove() }
        let service = HostsService(fixtureRoot: fixture.rootURL)
        await #expect(throws: (any Error).self) { _ = try await service.fileHasSaneHostsRules() }
        let link = fixture.rootURL.appendingPathComponent("isolated-hosts")
        let original = try Data(contentsOf: fixture.systemHostsURL)
        try fixture.fileManager.createSymbolicLink(at: link, withDestinationURL: fixture.systemHostsURL)
        await #expect(throws: (any Error).self) { try await service.activateProfile(Profile(name: "Linked", entries: []), interactive: false) }
        #expect(try Data(contentsOf: fixture.systemHostsURL) == original)
    }

    @Test("Customer-UI fixture env redirects storage off the real Application Support tree")
    func fixtureEnvSelectsExplicitStorageRoot() {
        let root = URL(fileURLWithPath: "/tmp/sanehosts-fixture-proof", isDirectory: true)
        let resolved = ProfileStore.fixtureStorageRoot(environment: [
            "SANEHOSTS_CUSTOMER_UI_FIXTURE": "1",
            "SANEHOSTS_FIXTURE_STORAGE": root.path
        ])
        #expect(resolved?.standardizedFileURL.path == root.standardizedFileURL.path)
        #expect(ProfileStore.fixtureStorageRoot(environment: [:]) == nil)
    }
}
