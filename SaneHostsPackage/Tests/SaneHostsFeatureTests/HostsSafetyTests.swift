import AppKit
import Foundation
@testable import SaneHostsFeature
import Testing

/// A store and a hosts file in a private folder. Nothing here can reach the
/// Mac's own hosts file: the service under test writes only to `hostsURL`.
@MainActor
final class FakeMac {
    let root: URL
    let hostsURL: URL
    let copiesURL: URL
    let store: ProfileStore
    let hosts: HostsService
    let allowlist: AllowlistStore
    private(set) var writes = 0
    private let counter: Counter

    final class Counter {
        var count = 0
        var failure: Error?
    }

    init(hosts text: String = "127.0.0.1 localhost\n::1 localhost\n") throws {
        try FileManager.default.createDirectory(
            at: FileManager.default.temporaryDirectory, withIntermediateDirectories: true
        )
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SaneHosts-Safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Profiles"), withIntermediateDirectories: true
        )
        let hostsURL = root.appendingPathComponent("hosts")
        self.hostsURL = hostsURL
        copiesURL = root.appendingPathComponent("Copies")
        try Data(text.utf8).write(to: hostsURL)
        store = ProfileStore(storageRootURL: root, systemHostsURL: hostsURL)
        allowlist = AllowlistStore(fileURL: root.appendingPathComponent("Allowlist.json"))
        let counter = Counter()
        self.counter = counter
        hosts = HostsService(hostsURL: hostsURL, copiesURL: copiesURL) { content in
            if let failure = counter.failure { throw failure }
            counter.count += 1
            try Data(content.utf8).write(to: hostsURL, options: .atomic)
        }
    }

    /// Stops `load()` from downloading Essentials.
    func addEssentials() throws {
        let essentials = Profile(name: "Essentials", entries: [.blocking("ads.example.com")], sortOrder: 5)
        try saveToDisk(essentials)
    }

    func saveToDisk(_ profile: Profile) throws {
        try JSONEncoder().encode(profile)
            .write(to: root.appendingPathComponent("Profiles/\(profile.id.uuidString).json"))
    }

    var writeCount: Int {
        counter.count
    }

    func failWrites(with error: Error?) {
        counter.failure = error
    }

    func hostsText() throws -> String {
        try String(contentsOf: hostsURL, encoding: .utf8)
    }

    func setHosts(_ text: String) throws {
        try Data(text.utf8).write(to: hostsURL)
    }

    func append(_ text: String) throws {
        try setHosts(hostsText() + text)
    }

    @discardableResult
    func turnOn(_ profile: Profile) async throws -> String? {
        try await ProtectionController.activate(
            profile, requireUnlock: false, store: store, hosts: hosts, allowlist: allowlist
        )
    }

    @discardableResult
    func turnOff() async throws -> String? {
        try await ProtectionController.deactivate(store: store, hosts: hosts)
    }

    func applyEditsToThisFile() {
        let hosts = hosts
        let allowlist = allowlist
        store.applyActiveProfile = { store in
            try await ProtectionController.reapplyActiveProfile(
                requireUnlock: false, store: store, hosts: hosts, allowlist: allowlist
            )
        }
    }

    func saved(_ profile: Profile) async throws -> Profile {
        try await store.fullProfile(for: store.latest(profile))
    }

    func copies() -> [URL] {
        (try? HostsFileCopies(directory: copiesURL).all()) ?? []
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

extension HostEntry {
    static func blocking(_ name: String, line: Int? = nil, mine: Bool = false) -> HostEntry {
        HostEntry(ipAddress: "0.0.0.0", hostnames: [name], lineNumber: line, isUserAdded: mine)
    }
}

/// What a customer's file can look like: comments, odd spacing, a name with an
/// underscore, a scoped address, a Windows line ending and Docker's section.
private let customersFile = """
##
# Host Database
##
127.0.0.1\tlocalhost
255.255.255.255\tbroadcasthost
::1             localhost
fe80::1%lo0     localhost
# my office
192.168.1.10   nas.home    # the   big one
127.0.0.1 my_app.test
10.0.0.9 crlf.example\r
# Added by Docker Desktop
192.168.1.20 host.docker.internal
# End of section

"""

@Suite("Finding 1: the hosts file keeps lines SaneHosts did not write", .serialized)
@MainActor
struct ForeignLinesTests {
    private let profile = Profile(name: "Mine", entries: [.blocking("ads.example.com"), .blocking("track.example.com")])

    @Test("Turning protection on adds one section and changes no other byte")
    func turnOnKeepsEverything() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try await mac.store.addEntry(.blocking("ads.example.com"), to: mine)

        try await mac.turnOn(mine)

        let text = try mac.hostsText()
        #expect(text.hasPrefix(customersFile))
        #expect(text.contains("0.0.0.0\tads.example.com\n"))
        #expect(text.hasSuffix("# ---- End Profile ----\n"))
    }

    @Test("Turning protection off gives back the customer's file byte for byte")
    func turnOffRestoresEveryByte() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        try await mac.turnOff()
        #expect(try Data(contentsOf: mac.hostsURL) == Data(customersFile.utf8))
        #expect(mac.store.activeProfile == nil)
    }

    @Test("Lines another program adds later survive every kind of write")
    func linesAddedLaterSurvive() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let first = try await mac.store.create(name: "First")
        let second = try await mac.store.create(name: "Second")
        try await mac.turnOn(first)
        let added = "# VPN\n192.168.1.10 nas.home\n127.0.0.1 my_app.test\n"
        try mac.append(added)

        try await mac.turnOn(second)
        #expect(try mac.hostsText().contains(added))
        #expect(try mac.hostsText().contains("Profile: Second"))
        #expect(try !mac.hostsText().contains("Profile: First"))

        try mac.allowlist.replace(with: HostAllowlist(domains: ["example.com"]))
        try await mac.store.addEntry(.blocking("new.test"), to: second)
        try await ProtectionController.reapplyActiveProfile(store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist)
        #expect(try mac.hostsText().contains(added))

        try await mac.turnOff()
        #expect(try mac.hostsText() == "127.0.0.1 localhost\n::1 localhost\n" + added)
    }

    @Test("Turning on and off again and again never grows the file")
    func repeatedSwitchingDoesNotGrow() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        for _ in 0 ..< 5 {
            try await mac.turnOn(mine)
            try await mac.turnOff()
        }
        #expect(try mac.hostsText() == customersFile)
    }

    @Test("Turn Off writes nothing when nothing is on")
    func turnOffWithNothingOnWritesNothing() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        try await mac.turnOff()
        #expect(mac.writeCount == 0)
        #expect(try mac.hostsText() == customersFile)
        #expect(mac.copies().isEmpty)
    }

    private static let oldFile = """
    ##
    # Host Database
    #
    # localhost is used to configure the loopback interface
    # when the system is booting.  Do not change this entry.
    ##
    # Managed by SaneHosts
    # Profile: Essentials
    # Last modified: 2026-11-02T09:00:00Z
    ##

    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1\tlocalhost

    # ---- Profile: Essentials ----
    0.0.0.0\told-ad.example.com
    # 0.0.0.0\tturned-off.example.com
    0.0.0.0\ta.example b.example # note
    # ---- End Profile ----
    """

    @Test("A file written by 1.1.30 is recognised, so nothing is doubled")
    func oldFileIsRecognised() async throws {
        let mac = try FakeMac(hosts: Self.oldFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Essentials")
        try await mac.store.addEntry(.blocking("ads.example.com"), to: mine)
        try await mac.turnOn(mine)

        let text = try mac.hostsText()
        #expect(!text.contains("old-ad.example.com"))
        #expect(!text.contains("turned-off.example.com"))
        #expect(!text.contains("# Managed by SaneHosts\n"))
        #expect(text.components(separatedBy: "# ---- Profile: ").count == 2)
        #expect(text.components(separatedBy: "\tlocalhost").count == 3)
        #expect(text.components(separatedBy: "# Host Database").count == 2)

        try await mac.turnOff()
        let off = try mac.hostsText()
        #expect(!off.contains("Profile"))
        #expect(!off.contains("example"))
        #expect(off.contains("127.0.0.1\tlocalhost"))
    }

    @Test("A line echoed onto the end of an old file comes back to life")
    func joinedLineIsRescued() async throws {
        let mac = try FakeMac(hosts: Self.oldFile + "192.168.1.10 nas.home\n10.0.0.5 printer.home\n")
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Essentials")
        try await mac.turnOn(mine)
        let lines = try mac.hostsText().components(separatedBy: "\n")
        #expect(lines.contains("192.168.1.10 nas.home"))
        #expect(lines.contains("10.0.0.5 printer.home"))
    }

    @Test("Generic profile labels alone do not give SaneHosts ownership")
    func unrelatedSection() {
        let personal = "# ---- Profile: VPN ----\n192.0.2.1\tvpn.home\n# ---- End Profile ----\n"
        let base = "127.0.0.1 localhost\n" + personal
        let file = HostsFileText(text: base)
        #expect(!file.hasSaneHostsRules)
        #expect(file.textWithoutSection() == base)
        let mine = Profile(name: "Mine", entries: [.blocking("ads.example.com")])
        let enabled = file.text(applying: mine)
        #expect(HostsFileText(text: enabled).textWithoutSection() == base)
        let idOnly = enabled.replacingOccurrences(of: HostsFileText.sectionNote + "\n", with: "")
        #expect(HostsFileText(text: idOnly).sectionProfileID == mine.id)
        #expect(HostsFileText(text: idOnly).textWithoutSection() == base)
    }

    @Test("A cut-off section ends where SaneHosts' own lines end")
    func cutOffSection() {
        let cut = "127.0.0.1\tlocalhost\n# ---- Profile: X ----\n# SaneHosts rewrites only the lines in this section.\n0.0.0.0\tone.example\n0.0.0.0\ttwo.example\n192.168.1.10 nas.home\n# mine\n"
        #expect(HostsFileText(text: cut).textWithoutSection() == "127.0.0.1\tlocalhost\n192.168.1.10 nas.home\n# mine\n")
        let half = "127.0.0.1\tlocalhost\n# ---- Profile: X ----\n# SaneHosts rewrites only the lines in this section.\n0.0.0.0\tone.example\n0.0."
        #expect(HostsFileText(text: half).textWithoutSection() == "127.0.0.1\tlocalhost\n")
    }

    @Test("A line typed inside the section is kept")
    func lineTypedInsideSection() {
        let text = "127.0.0.1 localhost\n# ---- Profile: X ----\n# SaneHosts rewrites only the lines in this section.\n0.0.0.0\tone.example\n192.168.1.10 nas.home\n# ---- End Profile ----\n"
        #expect(HostsFileText(text: text).textWithoutSection() == "127.0.0.1 localhost\n192.168.1.10 nas.home\n")
    }

    @Test("An entry the file already has outside the section is not written twice")
    func nothingIsDoubled() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        try mac.addEssentials()
        // First run copies the customer's entries into a profile, as before.
        for file in try FileManager.default.contentsOfDirectory(at: mac.root.appendingPathComponent("Profiles"), includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
        let existing = try await mac.store.create(name: "Existing Entries")
        try await mac.store.addEntries([
            HostEntry(ipAddress: "192.168.1.10", hostnames: ["nas.home"], comment: "the big one"),
            HostEntry(ipAddress: "10.1.1.1", hostnames: ["extra.home"])
        ], to: existing)
        try await mac.turnOn(existing)
        let text = try mac.hostsText()
        #expect(text.components(separatedBy: "nas.home").count == 2)
        #expect(text.contains("10.1.1.1\textra.home"))
    }

    @Test("An unreadable hosts file is never written over")
    func unreadableFileIsNotWritten() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mac.hostsURL.path)
        await #expect(throws: HostsServiceError.self) { try await mac.turnOn(mine) }
        await #expect(throws: HostsServiceError.self) { try await mac.turnOff() }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: mac.hostsURL.path)
        #expect(mac.writeCount == 0)
        #expect(try mac.hostsText() == customersFile)
        #expect(mac.store.activeProfile == nil)
    }

    @Test("A dated copy of the file is kept before another program's lines are touched")
    func datedCopies() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        let first = try #require(mac.copies().first)
        #expect(try Data(contentsOf: first) == Data(customersFile.utf8))
        #expect(first.lastPathComponent.hasPrefix("hosts-20"))

        // Our own last version needs no copy; a changed one does.
        try await mac.turnOff()
        #expect(mac.copies().count == 1)
        try mac.append("1.2.3.4 added.example\n")
        try await mac.turnOn(mine)
        #expect(mac.copies().count == 2)
        #expect(try String(contentsOf: #require(mac.copies().last), encoding: .utf8).contains("added.example"))
    }

    @Test("Retention ignores customer files, directories and symbolic links")
    func copyOwnership() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let copies = HostsFileCopies(directory: mac.copiesURL, limit: 2)
        let files = FileManager.default
        let folder = mac.copiesURL.appendingPathComponent("hosts-2000-01-01-000000-1.txt")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let personal = mac.copiesURL.appendingPathComponent("hosts-mine.txt")
        try Data("mine".utf8).write(to: personal)
        let link = mac.copiesURL.appendingPathComponent("hosts-2000-01-01-000000-2.txt")
        try files.createSymbolicLink(at: link, withDestinationURL: personal)
        for n in 1...5 { try copies.keep(Data("copy \(n)".utf8)) }
        #expect(try copies.all().count == 2)
        #expect(try String(contentsOf: personal, encoding: .utf8) == "mine")
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == personal.path)
        #expect(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("Old copies are cleared, but never the first one")
    func copiesAreLimited() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let copies = HostsFileCopies(directory: mac.copiesURL, limit: 4)
        for number in 0 ..< 9 {
            try copies.keep(Data("version \(number)".utf8), now: Date(timeIntervalSince1970: Double(1_700_000_000)))
        }
        let kept = try copies.all().map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(kept == ["version 0", "version 6", "version 7", "version 8"])
    }

    @Test("No copy, no write")
    func failedCopyStopsTheWrite() async throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try Data().write(to: mac.copiesURL) // a file where the folder should be
        await #expect(throws: HostsServiceError.self) { try await mac.turnOn(mine) }
        #expect(mac.writeCount == 0)
    }

    @Test("Nothing is written when the file already says the right thing")
    func sameContentIsNotWritten() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        try await mac.turnOn(mine)
        #expect(mac.writeCount == 1)
    }

    @Test("The helper accepts the kept lines, refuses new bad ones, and keeps the first copy")
    func helperKeepsForeignLines() throws {
        let mac = try FakeMac(hosts: customersFile)
        defer { mac.remove() }
        let helper = HostsFileReplacer(hostsPath: mac.hostsURL.path, owner: nil)
        let new = HostsFileText(text: customersFile).text(applying: profile)
        try helper.replace(with: new)
        #expect(try mac.hostsText() == new)
        #expect(try String(contentsOfFile: helper.backupPath, encoding: .utf8) == customersFile)

        #expect(throws: HostsFileReplacer.Refusal.self) { try helper.replace(with: new + "not a hosts line\n") }
        #expect(throws: HostsFileReplacer.Refusal.self) { try helper.replace(with: new + "1.2.3.4 other_bad\n") }
        #expect(try mac.hostsText() == new)

        try helper.replace(with: customersFile)
        #expect(try String(contentsOfFile: helper.backupPath, encoding: .utf8) == customersFile)
    }

    @Test("A helper from before this version is not given lines it would refuse")
    func oldHelperIsRecognised() {
        #expect(!HostsHelperConstants.keepsForeignLines(helperVersion: "1.0.1"))
        #expect(HostsHelperConstants.keepsForeignLines(helperVersion: "1.0.2"))
        #expect(HostsHelperConstants.keepsForeignLines(helperVersion: "1.0.10"))
        #expect(throws: (any Error).self) { try HostsContentValidator.validate(customersFile) }
    }

    @Test("First run copies the customer's entries into a profile and marks them as theirs")
    func firstRunCopiesEntries() async throws {
        let mac = try FakeMac(hosts: "127.0.0.1 localhost\n192.168.1.10 nas.home\n")
        defer { mac.remove() }
        await mac.store.load()
        let existing = try #require(mac.store.profiles.first { $0.name == "Existing Entries" })
        #expect(existing.entries.map(\.hostnames) == [["nas.home"]])
        #expect(existing.entries.allSatisfy { $0.isUserAdded })
        #expect(try mac.hostsText() == "127.0.0.1 localhost\n192.168.1.10 nas.home\n")
    }
}

@Suite("Findings 2 and 3: bad bytes and cut-off writes", .serialized)
@MainActor
struct UnreadableAndCutOffTests {
    @Test("One byte in an old encoding neither hides the profiles nor loses localhost")
    func oldEncodingByte() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        var bytes = Data("127.0.0.1 localhost\n# caf".utf8)
        bytes.append(0xE9)
        bytes.append(Data("\n# gr\u{00FC}n\n".utf8))
        try bytes.write(to: mac.hostsURL)

        await mac.store.load()
        #expect(mac.store.profiles.map(\.name) == ["Essentials"])
        #expect(mac.store.hostsFileIssue == nil)

        try await mac.turnOn(#require(mac.store.profiles.first))
        let text = try mac.hostsText()
        #expect(text.hasPrefix("127.0.0.1 localhost\n# caf\u{00E9}\n# gr\u{00FC}n\n"))
        // The copy holds the file exactly as it was.
        #expect(try Data(contentsOf: #require(mac.copies().first)) == bytes)
    }

    @Test("Profiles load, and the reason is kept, when the hosts file can't be read")
    func profilesLoadWithoutHostsFile() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mac.hostsURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: mac.hostsURL.path) }
        await mac.store.load()
        #expect(mac.store.profiles.map(\.name) == ["Essentials"])
        #expect(mac.store.hostsFileIssue?.contains("changed nothing") == true)
    }

    @Test("A file without localhost gets the standard lines back", arguments: ["", "# empty\n", "10.0.0.1 nas.home\n"])
    func localhostIsAlwaysThere(text: String) async throws {
        let mac = try FakeMac(hosts: text)
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        let written = try mac.hostsText()
        #expect(written.hasPrefix("127.0.0.1\tlocalhost\n255.255.255.255\tbroadcasthost\n::1\tlocalhost\n" + text))
    }

    @Test("A missing hosts file is made anew with the standard lines")
    func missingFile() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try FileManager.default.removeItem(at: mac.hostsURL)
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        #expect(try mac.hostsText().contains("127.0.0.1\tlocalhost\n"))
    }

    private func run(_ command: String) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private struct Route {
        let mac: FakeMac
        let newFile: URL
        let expected: URL
        var hosts: String {
            mac.hostsURL.path
        }

        @MainActor
        init(new: String = "127.0.0.1 localhost\n0.0.0.0 ads.example.com\n") throws {
            mac = try FakeMac()
            newFile = mac.root.appendingPathComponent("it's new")
            expected = mac.root.appendingPathComponent("expected")
            try Data(new.utf8).write(to: newFile)
            try FileManager.default.copyItem(at: mac.hostsURL, to: expected)
        }

        func command(owner: String = "\(getuid()):\(getgid())") -> String {
            HostsPasswordRoute.command(
                newFile: newFile.path, expectedFile: expected.path, hostsPath: hosts, owner: owner
            )
        }
    }

    @Test("The password route keeps a first copy and swaps the finished file in")
    func passwordRouteSwaps() throws {
        let route = try Route()
        defer { route.mac.remove() }
        let before = try route.mac.hostsText()
        #expect(try run(route.command()) == 0)
        #expect(try route.mac.hostsText() == "127.0.0.1 localhost\n0.0.0.0 ads.example.com\n")
        #expect(try String(contentsOfFile: route.hosts + ".sanehosts.backup", encoding: .utf8) == before)
        #expect(!FileManager.default.fileExists(atPath: route.hosts + ".sanehosts.new"))
        let mode = try FileManager.default.attributesOfItem(atPath: route.hosts)[.posixPermissions] as? Int
        #expect(mode == 0o644)
    }

    @Test("A copy that fails half way leaves the old file whole")
    func passwordRouteFailureKeepsOldFile() throws {
        let route = try Route()
        defer { route.mac.remove() }
        let before = try route.mac.hostsText()
        // Only root may give a file away, so this stops after the copy and before the swap.
        #expect(try run(route.command(owner: "root:wheel")) != 0)
        #expect(try route.mac.hostsText() == before)
        #expect(!FileManager.default.fileExists(atPath: route.hosts + ".sanehosts.new"))
    }

    @Test("The password route writes nothing when the file changed while the prompt was open")
    func passwordRouteSeesChanges() throws {
        let route = try Route()
        defer { route.mac.remove() }
        try route.mac.append("10.0.0.1 vpn.example\n")
        let now = try route.mac.hostsText()
        #expect(try run(route.command()) == Int32(HostsPasswordRoute.changedMeanwhileCode))
        #expect(try route.mac.hostsText() == now)
    }

    @Test("Neither route writes when the first copy can't be made")
    func noFirstCopyNoWrite() throws {
        let route = try Route()
        defer { route.mac.remove() }
        let before = try route.mac.hostsText()
        let part = route.hosts + ".sanehosts.backup.part"
        try FileManager.default.createDirectory(atPath: part + "/full", withIntermediateDirectories: true)
        #expect(try run(route.command()) == Int32(HostsPasswordRoute.backupFailedCode))
        #expect(try route.mac.hostsText() == before)

        #expect(FileManager.default.fileExists(atPath: part + "/full"))
        let helper = HostsFileReplacer(hostsPath: route.hosts, owner: nil)
        #expect(throws: HostsFileReplacer.Refusal.self) { try helper.replace(with: before + "0.0.0.0 ads.example.com\n") }
        #expect(try route.mac.hostsText() == before)
    }

    @Test("A file SaneHosts exports ends in a line break")
    func exportEndsInLineBreak() {
        #expect(HostsParser().merge(profile: Profile(name: "X"), systemEntries: []).hasSuffix("# ---- End Profile ----\n"))
    }
}

@Suite("Finding 4: lists can't slip in redirects", .serialized)
@MainActor
struct RedirectTests {
    @Test("Our own lists only ever block")
    func builtInListsOnlyBlock() async throws {
        let source = try #require(BlocklistCatalog.all.first)
        #expect(BlocklistCatalog.isBuiltIn(source.url))
        #expect(try !BlocklistCatalog.isBuiltIn(#require(URL(string: "https://example.com/mine.txt"))))
        let loaded = await PresetManager.collect([source]) { _ in
            [.blocking("ads.example.com"), HostEntry(ipAddress: "45.9.1.2", hostnames: ["www.mybank.com"])]
        }
        #expect(loaded.entries.map(\.hostnames) == [["ads.example.com"]])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixedListProtocol.self]
        let fetched = try await RemoteSyncService(session: URLSession(configuration: configuration)).fetch(from: source.url)
        #expect(fetched.entries.map(\.hostnames) == [["ads.example.com"]])
    }

    private func importedList(in mac: FakeMac) async throws -> (Profile, URL) {
        let list = mac.root.appendingPathComponent("list.txt")
        try Data("0.0.0.0 ads.example.com\n10.0.0.2 nas.home\n".utf8).write(to: list)
        let entries = try await RemoteSyncService().fetch(from: list).entries
        #expect(entries.count == 2) // a redirect chosen at import stays
        let profile = try await mac.store.createRemote(name: "My List", url: list, entries: entries)
        try Data("0.0.0.0 ads.example.com\n10.0.0.2 nas.home\n45.9.1.2 www.mybank.com\n0.0.0.0 new.example.com\n".utf8).write(to: list)
        return (profile, list)
    }

    @Test("A weekly update cannot undo a turn-off interrupted before saving the profile", arguments: [true, false])
    func interruptedTurnOff(reload: Bool) async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        let (profile, _) = try await importedList(in: mac)
        let baseline = try mac.hostsText()
        try await mac.turnOn(profile)
        try mac.setHosts(baseline)
        let writes = mac.writeCount
        if reload {
            await mac.store.load()
            #expect(mac.store.activeProfile == nil)
            await mac.store.load()
            #expect(mac.store.foundProtectionOff)
        }
        _ = try await BlocklistUpdater.update(
            profile, interactive: false, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist
        )
        #expect(mac.store.activeProfile == nil)
        #expect(mac.store.takeProtectionOffNotice())
        #expect(!mac.store.takeProtectionOffNotice())
        #expect(try await !mac.saved(profile).isActive)
        #expect(mac.writeCount == writes)
        #expect(try mac.hostsText() == baseline)
    }

    @Test("A weekly update leaves new redirects out and says how many")
    func silentUpdateLeavesRedirectsOut() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let (profile, _) = try await importedList(in: mac)
        let result = try await BlocklistUpdater.update(
            profile, interactive: false, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist
        )
        #expect(result.redirectsLeftOut == 1)
        let names = try await Set(mac.saved(profile).entries.flatMap(\.hostnames))
        #expect(names == ["ads.example.com", "nas.home", "new.example.com"])
    }

    @Test("The customer is asked, with the sites and addresses named, and the answer counts", arguments: [true, false])
    func customerDecides(answer: Bool) async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let (profile, _) = try await importedList(in: mac)
        var asked: [HostEntry] = []
        let result = try await BlocklistUpdater.update(
            profile, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist
        ) { redirects in
            asked = redirects
            return answer
        }
        #expect(asked.map(\.hostnames) == [["www.mybank.com"]])
        #expect(RedirectQuestion.details(asked).contains("www.mybank.com → 45.9.1.2"))
        #expect(result.redirectsLeftOut == (answer ? 0 : 1))
        let names = try await mac.saved(profile).entries.flatMap(\.hostnames)
        #expect(names.contains("www.mybank.com") == answer)
    }
}

/// Answers every request with one blocking line and one redirect.
final class FixedListProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("0.0.0.0 ads.example.com\n45.9.1.2 www.mybank.com\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Findings 5 to 13, 19 and 23: edits, lists and copies", .serialized)
@MainActor
struct EditAndListSafetyTests {
    private func source(_ path: String) throws -> String {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: package.appendingPathComponent("Sources/SaneHostsFeature/\(path)"), encoding: .utf8)
    }

    @Test("5: a line the customer edited survives the next list update")
    func editedLineSurvives() throws {
        var edited = HostEntry.blocking("shop.example.com", line: 7)
        edited.ipAddress = "192.168.1.50"
        edited.isUserAdded = true
        let merged = BlocklistMerge.refreshed(previous: [edited], fresh: [.blocking("shop.example.com", line: 7)])
        #expect(merged.map(\.ipAddress) == ["192.168.1.50"])
        let sheet = try source("Views/ProfileDetailComponents.swift")
        #expect(sheet.contains("updated.isUserAdded = true"))
    }

    @Test("6: an IPv4 and an IPv6 line for one site both survive an update and a merge")
    func ipv6LinesSurvive() async throws {
        let pair = [
            HostEntry(ipAddress: "127.0.0.1", hostnames: ["app.test"], lineNumber: 1),
            HostEntry(ipAddress: "::1", hostnames: ["app.test"], lineNumber: 2)
        ]
        let updated = BlocklistMerge.refreshed(previous: pair, fresh: pair)
        #expect(updated.map(\.ipAddress) == ["127.0.0.1", "::1"])

        let mac = try FakeMac()
        defer { mac.remove() }
        let one = try await mac.store.create(name: "One")
        try await mac.store.addEntries(pair, to: one)
        let two = try await mac.store.create(name: "Two")
        try await mac.store.addEntry(.blocking("app.test"), to: two)
        let merged = try await mac.store.merge(profiles: [one, two].map(mac.store.latest), name: "Both")
        #expect(merged.entries.map(\.ipAddress) == ["127.0.0.1", "::1"])
    }

    @Test("6: a site turned off stays off when the list brings its IPv6 line")
    func turnedOffSiteStaysOff() {
        var off = HostEntry.blocking("x.example.com", line: 1)
        off.isEnabled = false
        let merged = BlocklistMerge.refreshed(previous: [off], fresh: [
            .blocking("x.example.com", line: 1),
            HostEntry(ipAddress: "::", hostnames: ["x.example.com"], lineNumber: 2)
        ])
        #expect(merged.count == 2)
        #expect(merged.allSatisfy { !$0.isEnabled })
    }

    @Test("7: an edit to the active profile reaches the hosts file")
    func editIsApplied() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        mac.applyEditsToThisFile()
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        try await mac.store.addEntry(.blocking("now.example.com"), to: mine)
        await mac.store.waitForAppliedEdits()
        #expect(try mac.hostsText().contains("0.0.0.0\tnow.example.com"))
        #expect(mac.store.applyIssue == nil)
    }

    @Test("7: the customer is told when an edit was saved but not applied")
    func failedApplyIsReported() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        mac.applyEditsToThisFile()
        let mine = try await mac.store.create(name: "Mine")
        try await mac.turnOn(mine)
        mac.failWrites(with: HostsServiceError.userCancelled)
        try await mac.store.addEntry(.blocking("later.example.com"), to: mine)
        await mac.store.waitForAppliedEdits()
        #expect(mac.store.applyIssue?.contains("isn’t using it yet") == true)
        mac.failWrites(with: nil)

        // The next list update applies it, even when the lists did not change.
        let list = mac.root.appendingPathComponent("list.txt")
        try Data("0.0.0.0 listed.example.com\n".utf8).write(to: list)
        let listed = try await mac.store.createRemote(name: "Listed", url: list, entries: RemoteSyncService().fetch(from: list).entries)
        try await mac.turnOn(listed)
        try mac.setHosts("127.0.0.1 localhost\n")
        let result = try await BlocklistUpdater.update(listed, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist)
        #expect(!result.didChange)
        #expect(try mac.hostsText().contains("listed.example.com"))
    }

    @Test("8: opening or searching a large profile reads every entry")
    func largeProfileIsReadInFull() throws {
        let view = try source("Views/ProfileDetailView.swift")
        #expect(view.contains("let full = try await store.fullProfile(for: profile)"))
        #expect(view.contains("return entries.filter { entry in"))
        #expect(!view.contains("return profile.entries.filter"))
    }

    @Test("9: quick edits never undo each other")
    func quickEditsAllCount() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        let entries = (0 ..< 400).map { HostEntry.blocking("site\($0).example.com") }
        try await mac.store.addEntries(entries, to: mine)
        let onScreen = mac.store.latest(mine)
        let store = mac.store
        await withTaskGroup(of: Void.self) { group in
            for entry in entries.prefix(6) {
                group.addTask { try? await store.toggleEntry(entry, in: onScreen) }
            }
            group.addTask { try? await store.addEntry(.blocking("added.example.com"), to: onScreen) }
            group.addTask { try? await store.removeEntry(entries[10], from: onScreen) }
        }
        let saved = try await mac.saved(mine)
        #expect(saved.entries.filter { !$0.isEnabled }.count == 6)
        #expect(saved.entries.contains { $0.hostnames == ["added.example.com"] })
        #expect(saved.entries.count == 400)
    }

    @Test("9: turning a profile on does not bring back an old copy of it")
    func activationUsesTheSavedVersion() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let oldCopy = try await mac.store.create(name: "Mine")
        try await mac.store.addEntry(.blocking("kept.example.com"), to: oldCopy)
        try await mac.turnOn(oldCopy)
        #expect(try await mac.saved(oldCopy).entries.count == 1)
        #expect(try mac.hostsText().contains("kept.example.com"))
    }

    @Test("10: a protection level with a missing list is refused and the list is named")
    func missingListIsNamed() async throws {
        let sources = ProfilePreset.familySafe.blocklistSources
        let failing = try #require(sources.last)
        let loaded = await PresetManager.collect(sources) { source in
            if source.id == failing.id { throw PresetError.networkUnavailable }
            return [.blocking("\(source.id).example.com")]
        }
        #expect(loaded.missing == [failing.name])
        #expect(loaded.entries.count == sources.count - 1)
        #expect(PresetError.listsMissing(loaded.missing).localizedDescription.contains(failing.name))
        let presets = try source("Models/ProfilePresets.swift")
        #expect(presets.contains("throw PresetError.listsMissing(missing)"))
    }

    @Test("11: the end of the trial stops blocking even before the profiles have loaded")
    func trialEndLoadsFirst() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        let active = Profile(name: "Mine", entries: [.blocking("ads.example.com")], isActive: true)
        try mac.saveToDisk(active)
        try mac.setHosts(HostsFileText(text: "127.0.0.1 localhost\n").text(applying: active))

        #expect(mac.store.profiles.isEmpty)
        let outcome = await TrialExpiryProtection.stopProtection(store: mac.store, hostsService: mac.hosts)
        #expect(outcome == .off)
        #expect(try mac.hostsText() == "127.0.0.1 localhost\n")
        #expect(mac.store.activeProfile == nil)
    }

    @Test("Trial expiry reports failed removal and retries without losing other hosts entries")
    func trialExpiryRetry() async throws {
        let original = "127.0.0.1 localhost\n127.0.0.1 owner.invalid\n192.0.2.2 docker.invalid\n192.0.2.3 vpn.invalid\n"
        let mac = try FakeMac(hosts: original)
        defer { mac.remove() }
        try mac.addEssentials()
        let active = Profile(name: "Mine", entries: [.blocking("ad.invalid")], isActive: true)
        try mac.saveToDisk(active)
        let protected = HostsFileText(text: original).text(applying: active)
        try mac.setHosts(protected)
        mac.failWrites(with: HostsServiceError.userCancelled)
        let failed = await TrialExpiryProtection.stopProtection(store: mac.store, hostsService: mac.hosts)
        #expect(failed == .retry)
        #expect(try mac.hostsText() == protected)
        #expect(mac.store.activeProfile != nil)
        mac.failWrites(with: nil)
        let retried = await TrialExpiryProtection.stopProtection(store: mac.store, hostsService: mac.hosts)
        #expect(retried == .off)
        #expect(try mac.hostsText() == original)
        #expect(mac.store.activeProfile == nil)
    }

    @Test("12: exporting several profiles never replaces a file")
    func exportPicksUnusedNames() throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        var names: [String] = []
        for _ in 0 ..< 3 {
            let url = ExportFile.unusedURL(in: mac.root, profileName: "Work")
            try Data("mine".utf8).write(to: url)
            names.append(url.lastPathComponent)
        }
        #expect(names == ["Work.hosts", "Work 2.hosts", "Work 3.hosts"])
    }

    @Test("13: bulk delete and list updates keep a copy of the profile first")
    func copiesBeforeBulkDeleteAndUpdate() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let list = mac.root.appendingPathComponent("list.txt")
        try Data("0.0.0.0 one.example.com\n0.0.0.0 two.example.com\n".utf8).write(to: list)
        let profile = try await mac.store.createRemote(
            name: "Listed", url: list, entries: RemoteSyncService().fetch(from: list).entries
        )
        let backups = mac.root.appendingPathComponent("Backups")
        func backupCounts() throws -> [Int] {
            try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
                .map { try JSONDecoder().decode(Profile.self, from: Data(contentsOf: $0)).entries.count }
                .sorted()
        }
        try await mac.store.bulkRemoveEntries(ids: [profile.entries[0].id], from: profile)
        #expect(try backupCounts() == [2])
        _ = try await BlocklistUpdater.update(profile, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist)
        #expect(try backupCounts() == [1, 2])

        let view = try source("Views/ProfileDetailView.swift")
        #expect(view.contains("showingBulkDeleteConfirmation = true"))
    }

    @Test("15: the sheets stay open and show why a save failed")
    func sheetsShowErrors() throws {
        let sheets = try source("Views/ProfileDetailComponents.swift") + source("Views/ProfileCreationSheets.swift")
        #expect(!sheets.contains("try? await store"))
        #expect(HostsServiceError.saveErrorMessage(for: HostsServiceError.userCancelled).contains("prompt was closed"))
    }

    @Test("19: Allowed Sites waits its turn instead of giving up")
    func changesWaitTheirTurn() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let mine = try await mac.store.create(name: "Mine")
        try await mac.store.addEntry(.blocking("shop.example.com"), to: mine)
        try await mac.turnOn(mine)
        async let first: String? = mac.turnOn(mine)
        try mac.allowlist.replace(with: HostAllowlist(domains: ["shop.example.com"]))
        async let second: String? = ProtectionController.reapplyActiveProfile(
            requireUnlock: false, store: mac.store, hosts: mac.hosts, allowlist: mac.allowlist
        )
        _ = try await (first, second)
        #expect(try !mac.hostsText().contains("shop.example.com"))
        #expect(try !source("Views/MainView+Actions.swift").contains("store.activeProfile != nil, !isActivating"))
    }

    @Test("23: the hosts file decides what is on after a crash", arguments: [true, false])
    func launchMatchesTheFile(fileCarriesID: Bool) async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        let mine = Profile(name: "Mine", entries: [.blocking("ads.example.com")])
        try mac.saveToDisk(mine)
        var text = HostsFileText(text: "127.0.0.1 localhost\n").text(applying: mine)
        if !fileCarriesID {
            text = text.replacingOccurrences(of: "# SaneHosts profile ID: \(mine.id.uuidString)\n", with: "")
        }
        try mac.setHosts(text)
        await mac.store.load()
        if fileCarriesID {
            #expect(mac.store.activeProfile?.id == mine.id)
        } else {
            // An inactive namesake does not establish ownership after a crash.
            #expect(mac.store.activeProfile == nil)
            #expect(mac.store.orphanedRulesName == mine.name)
            #expect(try mac.hostsText() == text)
            #expect(mac.writeCount == 0)
        }
    }

    @Test("An orphaned section can be removed from the alert without the Dock menu")
    func removeRulesButton() throws {
        let main = try source("Views/MainView.swift")
        let actions = try source("Views/MainView+Actions.swift")
        #expect(main.contains("Button(\"Remove Rules\", role: .destructive, action: deactivateProfile)"))
        #expect(!actions.contains("choose View > Turn Off Protection"))
        #expect(actions.contains("store.unreadableProfiles"))
        #expect(actions.contains("store.takeProtectionOffNotice()"))
        #expect(main.contains("activationWarning == orphanedRulesMessage"))
        #expect(actions.contains("Your hosts file still holds SaneHosts rules"))
        #expect(!actions.contains("a profile that is no longer here"))
    }

    @Test("23: rules from a profile that is gone are reported, and Turn Off removes them")
    func orphanedRules() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        try mac.addEssentials()
        let gone = Profile(name: "Gone", entries: [.blocking("ads.example.com")])
        try mac.setHosts(HostsFileText(text: "127.0.0.1 localhost\n").text(applying: gone))
        await mac.store.load()
        #expect(mac.store.activeProfile == nil)
        #expect(mac.store.orphanedRulesName == "Gone")
        try await mac.turnOff()
        #expect(try mac.hostsText() == "127.0.0.1 localhost\n")
        #expect(mac.store.orphanedRulesName == nil)
    }
}

// MARK: - Bugs customers already met once

/// Stands in for the privileged helper. It writes only to the test's own file.
private actor FakeHelper: HostsHelperTalking {
    private let hostsURL: URL
    private let isRunning: Bool
    private let refusal: String?
    private let refreshesDNS: Bool
    private(set) var refreshes = 0

    init(hostsURL: URL, isRunning: Bool = true, refusal: String? = nil, refreshesDNS: Bool = true) {
        self.hostsURL = hostsURL
        self.isRunning = isRunning
        self.refusal = refusal
        self.refreshesDNS = refreshesDNS
    }

    func isHelperRunning() async -> Bool {
        isRunning
    }

    func runningHelperVersion() async -> String? {
        isRunning ? HostsHelperConstants.version : nil
    }

    func writeHostsFile(content: String) async throws {
        if let refusal { throw HostsHelperError.writeFailed(refusal) }
        try Data(content.utf8).write(to: hostsURL, options: .atomic)
    }

    func flushDNSCache() async throws {
        refreshes += 1
        if !refreshesDNS { throw HostsHelperError.writeFailed("not refreshed") }
    }
}

/// Stands in for the macOS password prompt and counts how often it opens.
@MainActor
private final class FakePasswordPrompt: HostsPrivilegedWriteFallback {
    private let hostsURL: URL
    private let refreshesDNS: Bool
    private(set) var timesAsked = 0

    init(hostsURL: URL, refreshesDNS: Bool = true) {
        self.hostsURL = hostsURL
        self.refreshesDNS = refreshesDNS
    }

    func writeHostsFile(_ plan: HostsWritePlan) async throws -> HostsPrivilegedWriteResult {
        timesAsked += 1
        try Data(plan.content.utf8).write(to: hostsURL, options: .atomic)
        return HostsPrivilegedWriteResult(didRefreshDNSCache: refreshesDNS)
    }
}

/// Holds the first write open until the test lets it finish.
@MainActor
private final class HeldWrite {
    private(set) var count = 0
    private var waiting: CheckedContinuation<Void, Never>?

    var isHeld: Bool {
        waiting != nil
    }

    func begin() async {
        count += 1
        guard count == 1 else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func finish() {
        waiting?.resume()
        waiting = nil
    }
}

@Suite("Past customer bugs stay fixed", .serialized)
@MainActor
struct PastCustomerBugTests {
    private let profile = Profile(name: "Mine", entries: [.blocking("ads.example.com")])

    private func service(_ mac: FakeMac, _ helper: FakeHelper, _ prompt: FakePasswordPrompt) -> HostsService {
        HostsService(hostsURL: mac.hostsURL, copiesURL: mac.copiesURL, helper: helper, passwordRoute: prompt)
    }

    @Test("A failed save never opens a second password prompt")
    func failedSaveNeverAsksAgain() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let before = try mac.hostsText()
        let prompt = FakePasswordPrompt(hostsURL: mac.hostsURL)
        let refusing = service(mac, FakeHelper(hostsURL: mac.hostsURL, refusal: "disk full"), prompt)
        await #expect(throws: HostsServiceError.self) { _ = try await refusing.activateProfile(profile) }
        #expect(prompt.timesAsked == 0)
        #expect(try mac.hostsText() == before)

        // With no helper to reach, the password prompt is the right way in.
        let missing = service(mac, FakeHelper(hostsURL: mac.hostsURL, isRunning: false), prompt)
        try await missing.activateProfile(profile)
        #expect(prompt.timesAsked == 1)
        #expect(try mac.hostsText().contains("ads.example.com"))
    }

    @Test("The customer is told when the Mac did not pick up the change")
    func staleLookupsAreReported() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        for (byPassword, refreshed) in [(true, true), (true, false), (false, true), (false, false)] {
            try mac.setHosts("127.0.0.1 localhost\n")
            let helper = FakeHelper(hostsURL: mac.hostsURL, isRunning: !byPassword, refreshesDNS: refreshed)
            let prompt = FakePasswordPrompt(hostsURL: mac.hostsURL, refreshesDNS: refreshed)
            let warning = try await service(mac, helper, prompt).activateProfile(profile)
            #expect((warning == nil) == refreshed)
            #expect(prompt.timesAsked == (byPassword ? 1 : 0))
            #expect(await helper.refreshes == (byPassword ? 0 : 1))
            #expect(try mac.hostsText().contains("ads.example.com"))
        }
    }

    @Test("A second change can't overwrite one that is still being saved")
    func overlappingWritesAreRefused() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let hostsURL = mac.hostsURL
        let held = HeldWrite()
        let hosts = HostsService(hostsURL: hostsURL, copiesURL: mac.copiesURL) { content in
            await held.begin()
            try Data(content.utf8).write(to: hostsURL, options: .atomic)
        }
        let mine = profile
        let first = Task { @MainActor in _ = try await hosts.activateProfile(mine) }
        for _ in 0 ..< 500 where !held.isHeld {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(held.isHeld)

        do {
            _ = try await hosts.activateProfile(Profile(name: "Other", entries: [.blocking("other.example.com")]))
            Issue.record("The second change was written while the first was still being saved")
        } catch HostsServiceError.writeInProgress {
            // Refused, so the customer can try again.
        }
        held.finish()
        try await first.value
        #expect(held.count == 1)
        #expect(try mac.hostsText().contains("ads.example.com"))
        #expect(try !mac.hostsText().contains("other.example.com"))
    }

    @Test("A block list is never taken over an unprotected connection")
    func unprotectedListsAreRefused() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixedListProtocol.self]
        let lists = RemoteSyncService(session: URLSession(configuration: configuration))
        let safe = try #require(URL(string: "https://lists.example/hosts"))
        let unsafe = try #require(URL(string: "http://lists.example/hosts"))
        #expect(try await lists.fetch(from: safe).entryCount > 0)
        do {
            _ = try await lists.fetch(from: unsafe)
            Issue.record("The list was accepted over HTTP, where anyone on the network could change it")
        } catch RemoteSyncError.insecureURL {
            // Refused before anything is imported.
        }
    }

    @Test("A profile can't be saved with a blank or endless name")
    func unusableNamesAreRefused() async throws {
        let mac = try FakeMac()
        defer { mac.remove() }
        let store = mac.store
        let list = try #require(URL(string: "https://lists.example/hosts"))
        for blank in ["", "   ", " \n\t"] {
            await #expect(throws: ProfileStoreError.self) { _ = try await store.create(name: blank) }
            await #expect(throws: ProfileStoreError.self) {
                _ = try await store.createRemote(name: blank, url: list, entries: [.blocking("ads.example.com")])
            }
            await #expect(throws: ProfileStoreError.self) {
                _ = try await store.createMerged(name: blank, entries: [.blocking("ads.example.com")], sourceCount: 2)
            }
            await #expect(throws: ProfileStoreError.self) { _ = try await store.merge(profiles: [], name: blank) }
        }
        #expect(store.profiles.isEmpty)
        let long = try await store.create(name: "  " + String(repeating: "a", count: 300) + " ")
        #expect(long.name == String(repeating: "a", count: 100))
    }
}
