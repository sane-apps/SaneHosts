import Foundation
@testable import SaneHostsFeature
import SaneUI
import Testing

private final class TrialKeychain: KeychainServiceProtocol, @unchecked Sendable {
    let unreadable: Bool
    init(unreadable: Bool) { self.unreadable = unreadable }
    func bool(forKey _: String) throws -> Bool? { nil }
    func set(_: Bool, forKey _: String) throws {}
    func set(_: String, forKey _: String) throws {}
    func delete(_: String) throws {}
    func string(forKey key: String) throws -> String? {
        if unreadable, key == "license_key" { throw CocoaError(.fileReadNoPermission) }
        return nil
    }
}

@MainActor
@Suite("Protection ownership", .serialized)
struct ProtectionOwnershipTests {
    @Test("An expired account cannot remove another library's rules", arguments: [true, false])
    func anotherLibrary(legacy: Bool) async throws {
        let owner = try FakeMac()
        let other = try FakeMac()
        defer { owner.remove(); other.remove() }
        let profile = Profile(name: "Essentials", entries: [.blocking("ad.invalid")], isActive: true)
        try owner.saveToDisk(profile)
        try other.addEssentials()
        let library = ProfileStore(storageRootURL: other.root, systemHostsURL: owner.hostsURL)
        let original = try owner.hostsText()
        let protected = legacy
            ? "# Managed by SaneHosts\n# Profile: Essentials\n##\n" + original +
              "# ---- Profile: Essentials ----\n0.0.0.0\tad.invalid\n# ---- End Profile ----"
            : HostsFileText(text: original).text(applying: profile)
        try owner.setHosts(protected)
        let foreign = await TrialExpiryProtection.stopProtection(store: library, hostsService: owner.hosts)
        #expect(foreign == .skipped)
        #expect(try owner.hostsText() == protected)
        #expect(owner.writeCount == 0)
        let own = await TrialExpiryProtection.stopProtection(store: owner.store, hostsService: owner.hosts)
        #expect(own == .off)
        #expect(try !owner.hostsText().contains("ad.invalid"))
    }

    @Test("Only a readable missing key permits trial shutdown", arguments: [true, false])
    func credentialRead(unreadable: Bool) async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let active = Profile(name: "Essentials", entries: [.blocking("ad.invalid")], isActive: true)
        try mac.saveToDisk(active)
        let original = try mac.hostsText()
        let protected = HostsFileText(text: original).text(applying: active)
        try mac.setHosts(protected)
        let suite = "hosts-expiry-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Date().addingTimeInterval(-18 * 86400).timeIntervalSince1970, forKey: "hosts.started_at")
        let service = LicenseService(
            appName: "SaneHosts", checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanehosts"),
            keychain: TrialKeychain(unreadable: unreadable), proTrial: .init(storageKeyPrefix: "hosts"),
            userDefaults: defaults
        )
        service.checkCachedLicense()
        #expect(service.hasExpiredProTrial)
        #expect(service.credentialUnreadable == unreadable)
        let outcome = await TrialExpiryProtection.deactivateIfNeeded(
            licenseService: service, store: mac.store, hostsService: mac.hosts, environment: [:]
        )
        #expect(outcome == (unreadable ? .skipped : .off))
        #expect(try mac.hostsText() == (unreadable ? protected : original))
    }

    @Test("An unreadable file remains intact alongside a readable profile")
    func unreadableProfile() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        let folder = mac.root.appendingPathComponent("Profiles")
        let backups = mac.root.appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + ".json")
        let data = Data("do not quarantine".utf8)
        try data.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let archive = ProfileBackupArchive(profilesDirectoryURL: folder, backupsDirectoryURL: backups, maxBackupsPerProfile: 2)
        let loader = ProfileDirectoryLoader(profilesDirectoryURL: folder, backupsDirectoryURL: backups,
                                            largeProfilePreviewEntryLimit: 10, largeProfileSummaryThresholdBytes: 100000, archive: archive)
        let result = try await loader.load { _ in Issue.record("Unexpected recovery") }
        #expect(result.profiles.map(\.name) == ["Essentials"])
        #expect(result.unreadable == [file.lastPathComponent])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == data)
    }

    @Test("Declining a changed redirect retains the known address", arguments: [false, true])
    func changedRedirect(approve: Bool) async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let list = mac.root.appendingPathComponent("redirect.txt")
        try Data("10.0.0.2 nas.home\n".utf8).write(to: list)
        let entries = try await RemoteSyncService().fetch(from: list).entries
        let profile = try await mac.store.createRemote(name: "Network", url: list, entries: entries)
        try Data("10.0.0.3 nas.home\n".utf8).write(to: list)
        _ = try await BlocklistUpdater.update(
            profile, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist
        ) { _ in approve }
        let saved = try await mac.saved(profile)
        #expect(saved.entries.map(\.ipAddress) == [approve ? "10.0.0.3" : "10.0.0.2"])
    }

    @Test("Pasted names use the same whitespace rules as validation")
    func whitespace() {
        #expect(HostnameInput.names(" a.test\tb.test  c.test\n") == ["a.test", "b.test", "c.test"])
    }
}
