import Foundation
import Security
import Testing

/// Behavioral check of the privileged helper's caller requirement (#2215 follow-up
/// for the Setapp build). The helper is a separate target, so the requirement is
/// read from its source and evaluated with the Security framework against real
/// code on disk: it must refuse unsigned, ad-hoc and other-team callers, and accept
/// only Developer ID code from our team with one of the two SaneHosts bundle IDs.
struct HelperCallerRequirementTests {
    static let teamID = "M78L6FXD48"
    static let directBundleID = "com.mrsane.SaneHosts"
    static let setappBundleID = "com.mrsane.SaneHosts-setapp"

    private static var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// The requirement string exactly as the helper compiles it.
    static func helperRequirementText() throws -> String {
        let source = try String(
            contentsOf: projectRoot.appendingPathComponent("SaneHostsHelper/main.swift"),
            encoding: .utf8
        )
        let declaration = try #require(source.range(of: "static let clientRequirement ="))
        let afterDeclaration = source[declaration.upperBound...]
        let open = try #require(afterDeclaration.firstIndex(of: "\""))
        var literal = ""
        var index = afterDeclaration.index(after: open)
        while index < afterDeclaration.endIndex {
            let character = afterDeclaration[index]
            if character == "\\" {
                index = afterDeclaration.index(after: index)
                literal.append(afterDeclaration[index])
            } else if character == "\"" {
                return literal
            } else {
                literal.append(character)
            }
            index = afterDeclaration.index(after: index)
        }
        Issue.record("clientRequirement string literal is not closed")
        return literal
    }

    static func compiledRequirement() throws -> SecRequirement {
        var requirement: SecRequirement?
        let status = try SecRequirementCreateWithString(helperRequirementText() as CFString, [], &requirement)
        #expect(status == errSecSuccess, "requirement must compile, got \(status)")
        return try #require(requirement)
    }

    /// True when the code at `url` satisfies the helper's requirement.
    static func helperAccepts(_ url: URL) throws -> Bool {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else { return false }
        let status = try SecStaticCodeCheckValidity(staticCode, SecCSFlags(), compiledRequirement())
        return status == errSecSuccess
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// A fresh copy of /usr/bin/true in a temporary folder.
    static func scratchBinary(named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sanehosts-requirement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        return binary
    }

    // MARK: - Shape: only one bundle ID was added

    @Test("Requirement keeps the Apple anchor and our team, and names exactly the two SaneHosts bundle IDs")
    func requirementShape() throws {
        let text = try Self.helperRequirementText()
        _ = try Self.compiledRequirement()

        #expect(text.hasPrefix("anchor apple generic and certificate leaf[subject.OU] = \"\(Self.teamID)\" and ("))
        let identifiers = text.matches(of: #/identifier "([^"]+)"/#).map { String($0.output.1) }
        #expect(Set(identifiers) == [Self.directBundleID, Self.setappBundleID])
        #expect(identifiers.count == 2)
        // The bundle IDs are only ever OR-ed with each other; the team and anchor
        // clauses stay AND-ed in front of them.
        #expect(text.components(separatedBy: " or ").count == 2)
        #expect(!text.contains("identifier \"com.mrsane.SaneHosts\" or anchor"))
    }

    // MARK: - Refusals

    @Test("Helper refuses an unsigned caller")
    func refusesUnsignedCaller() throws {
        let binary = try Self.scratchBinary(named: "unsigned-caller")
        try Self.run("/usr/bin/codesign", ["--remove-signature", binary.path])
        #expect(try Self.run("/usr/bin/codesign", ["-v", binary.path]) != 0, "fixture must really be unsigned")
        #expect(try !Self.helperAccepts(binary))
    }

    @Test("Helper refuses ad-hoc signed callers that claim either SaneHosts bundle ID", arguments: [
        HelperCallerRequirementTests.directBundleID, HelperCallerRequirementTests.setappBundleID
    ])
    func refusesAdHocCallerWithOurBundleID(bundleID: String) throws {
        let binary = try Self.scratchBinary(named: "adhoc-caller")
        let status = try Self.run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", bundleID, binary.path])
        #expect(status == 0, "ad-hoc fixture must sign")
        #expect(try !Self.helperAccepts(binary))
    }

    @Test("Helper refuses Apple-signed code from another team")
    func refusesOtherTeamAppleSignedCode() throws {
        // /usr/bin/true passes "anchor apple generic" but is not our team or app.
        #expect(try !Self.helperAccepts(URL(fileURLWithPath: "/usr/bin/true")))
    }

    @Test("Helper refuses a real Developer ID app from another team", .enabled(if: HelperCallerRequirementTests.otherTeamApp() != nil))
    func refusesOtherTeamDeveloperIDApp() throws {
        let app = try #require(Self.otherTeamApp())
        #expect(try !Self.helperAccepts(app))
    }

    @Test("Helper refuses our own team's other apps", .enabled(if: HelperCallerRequirementTests.ownTeamOtherApp() != nil))
    func refusesOwnTeamOtherApp() throws {
        let app = try #require(Self.ownTeamOtherApp())
        #expect(try !Self.helperAccepts(app))
    }

    // MARK: - Acceptance of the real apps

    @Test("Helper accepts the installed direct SaneHosts app", .enabled(if: HelperCallerRequirementTests.installedDirectApp() != nil))
    func acceptsInstalledDirectApp() throws {
        let app = try #require(Self.installedDirectApp())
        #expect(try Self.helperAccepts(app))
    }

    /// Set SANEHOSTS_REQUIREMENT_ACCEPT_APPS to a colon-separated list of signed
    /// SaneHosts builds (for example the notarized Setapp build) to prove the
    /// helper accepts each of them.
    @Test("Helper accepts each signed SaneHosts build listed in SANEHOSTS_REQUIREMENT_ACCEPT_APPS",
          .enabled(if: !HelperCallerRequirementTests.extraAcceptApps().isEmpty))
    func acceptsListedSaneHostsBuilds() throws {
        for app in Self.extraAcceptApps() {
            #expect(try Self.helperAccepts(app), "helper must accept \(app.path)")
        }
    }

    // MARK: - Fixture discovery

    static func installedDirectApp() -> URL? {
        let app = URL(fileURLWithPath: "/Applications/SaneHosts.app")
        return bundleIdentifier(of: app) == directBundleID ? app : nil
    }

    static func ownTeamOtherApp() -> URL? {
        ["/Applications/SaneClip.app", "/Applications/SaneClick.app", "/Applications/SaneSales.app"]
            .map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func otherTeamApp() -> URL? {
        ["/Applications/Brave Browser.app", "/Applications/Google Chrome.app", "/Applications/Firefox.app"]
            .map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func extraAcceptApps() -> [URL] {
        (ProcessInfo.processInfo.environment["SANEHOSTS_REQUIREMENT_ACCEPT_APPS"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0)) }
    }

    static func bundleIdentifier(of app: URL) -> String? {
        Bundle(url: app)?.bundleIdentifier
    }
}
