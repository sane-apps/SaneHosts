import Foundation
import Security
import Testing

/// Behavioral check of the privileged helper's caller requirements (#2215 and the
/// Setapp build). Each build has its own helper with its own launchd label, and
/// each helper accepts only its own app: Apple-issued certificate, our team, and
/// that build's bundle ID. The helper is a separate target, so the requirements
/// are read from its source and evaluated with the Security framework against
/// real code on disk.
struct HelperCallerRequirementTests {
    static let teamID = "M78L6FXD48"
    static let directBundleID = "com.mrsane.SaneHosts"
    static let setappBundleID = "com.mrsane.SaneHosts-setapp"

    /// The requirement the released direct helper (1.1.29, helper 1.0.1) enforces.
    /// The direct helper must keep enforcing exactly this, so existing customers
    /// see no change.
    static let releasedDirectRequirement =
        "anchor apple generic and certificate leaf[subject.OU] = \"M78L6FXD48\" and identifier \"com.mrsane.SaneHosts\""

    static let requirementNames = ["directClientRequirement", "setappClientRequirement"]

    private static var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func helperSource() throws -> String {
        try String(contentsOf: projectRoot.appendingPathComponent("SaneHostsHelper/main.swift"), encoding: .utf8)
    }

    /// The string literal assigned to `static let <name> =` in the helper source.
    static func helperStringLiteral(named name: String) throws -> String {
        let source = try helperSource()
        let declaration = try #require(source.range(of: "static let \(name) ="), "helper must declare \(name)")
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
        Issue.record("\(name) string literal is not closed")
        return literal
    }

    static func compiledRequirement(named name: String) throws -> SecRequirement {
        var requirement: SecRequirement?
        let status = try SecRequirementCreateWithString(helperStringLiteral(named: name) as CFString, [], &requirement)
        #expect(status == errSecSuccess, "\(name) must compile, got \(status)")
        return try #require(requirement)
    }

    /// True when the code at `url` satisfies the named helper requirement.
    static func helper(_ name: String, accepts url: URL) throws -> Bool {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else { return false }
        let status = try SecStaticCodeCheckValidity(staticCode, SecCSFlags(), compiledRequirement(named: name))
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

    // MARK: - Shape

    @Test("Direct helper keeps exactly the requirement shipped in 1.1.29")
    func directRequirementIsUnchanged() throws {
        #expect(try Self.helperStringLiteral(named: "directClientRequirement") == Self.releasedDirectRequirement)
    }

    @Test("Setapp helper requirement differs from the direct one only in the bundle ID")
    func setappRequirementShape() throws {
        let setapp = try Self.helperStringLiteral(named: "setappClientRequirement")
        #expect(setapp == Self.releasedDirectRequirement.replacingOccurrences(
            of: "identifier \"\(Self.directBundleID)\"",
            with: "identifier \"\(Self.setappBundleID)\""
        ))
        // One identifier only, AND-ed after the anchor and team clauses.
        #expect(setapp.matches(of: #/identifier "([^"]+)"/#).count == 1)
        #expect(!setapp.contains(" or "))
    }

    @Test("Each build's helper compiles its own requirement", arguments: [
        ("SETAPP", "setappClientRequirement"), ("direct", "directClientRequirement")
    ])
    func helperPicksRequirementPerBuild(build: String, name: String) throws {
        let source = try Self.helperSource()
        let ifSetapp = try #require(source.range(of: "#if SETAPP"))
        let elseBranch = try #require(source.range(of: "#else", range: ifSetapp.upperBound ..< source.endIndex))
        let endif = try #require(source.range(of: "#endif", range: elseBranch.upperBound ..< source.endIndex))
        let branch = build == "SETAPP"
            ? source[ifSetapp.upperBound ..< elseBranch.lowerBound]
            : source[elseBranch.upperBound ..< endif.lowerBound]
        #expect(branch.contains("static let clientRequirement = \(name)"))
        #expect(source.contains("newConnection.setCodeSigningRequirement(HelperIdentity.clientRequirement)"))
    }

    // MARK: - Refusals (both helpers)

    @Test("Helper refuses an unsigned caller", arguments: HelperCallerRequirementTests.requirementNames)
    func refusesUnsignedCaller(name: String) throws {
        let binary = try Self.scratchBinary(named: "unsigned-caller")
        try Self.run("/usr/bin/codesign", ["--remove-signature", binary.path])
        #expect(try Self.run("/usr/bin/codesign", ["-v", binary.path]) != 0, "fixture must really be unsigned")
        #expect(try !Self.helper(name, accepts: binary))
    }

    @Test("Helper refuses ad-hoc signed callers that claim either SaneHosts bundle ID", arguments: [
        ("directClientRequirement", HelperCallerRequirementTests.directBundleID),
        ("directClientRequirement", HelperCallerRequirementTests.setappBundleID),
        ("setappClientRequirement", HelperCallerRequirementTests.directBundleID),
        ("setappClientRequirement", HelperCallerRequirementTests.setappBundleID)
    ])
    func refusesAdHocCallerWithOurBundleID(name: String, bundleID: String) throws {
        let binary = try Self.scratchBinary(named: "adhoc-caller")
        let status = try Self.run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", bundleID, binary.path])
        #expect(status == 0, "ad-hoc fixture must sign")
        #expect(try !Self.helper(name, accepts: binary))
    }

    @Test("Helper refuses Apple-signed code from another team", arguments: HelperCallerRequirementTests.requirementNames)
    func refusesOtherTeamAppleSignedCode(name: String) throws {
        // /usr/bin/true passes "anchor apple generic" but is not our team or app.
        #expect(try !Self.helper(name, accepts: URL(fileURLWithPath: "/usr/bin/true")))
    }

    @Test("Helper refuses a real Developer ID app from another team",
          .enabled(if: HelperCallerRequirementTests.otherTeamApp() != nil),
          arguments: HelperCallerRequirementTests.requirementNames)
    func refusesOtherTeamDeveloperIDApp(name: String) throws {
        let app = try #require(Self.otherTeamApp())
        #expect(try !Self.helper(name, accepts: app))
    }

    @Test("Helper refuses our own team's other apps",
          .enabled(if: HelperCallerRequirementTests.ownTeamOtherApp() != nil),
          arguments: HelperCallerRequirementTests.requirementNames)
    func refusesOwnTeamOtherApp(name: String) throws {
        let app = try #require(Self.ownTeamOtherApp())
        #expect(try !Self.helper(name, accepts: app))
    }

    // MARK: - Each helper accepts only its own app

    @Test("Direct helper accepts the installed direct app; the Setapp helper refuses it",
          .enabled(if: HelperCallerRequirementTests.installedDirectApp() != nil))
    func installedDirectAppMatchesOnlyDirectHelper() throws {
        let app = try #require(Self.installedDirectApp())
        #expect(try Self.helper("directClientRequirement", accepts: app))
        #expect(try !Self.helper("setappClientRequirement", accepts: app))
    }

    /// Set SANEHOSTS_REQUIREMENT_SETAPP_APPS to a colon-separated list of signed
    /// Setapp builds (for example the notarized archive's app) to prove the
    /// Setapp helper accepts each of them and the direct helper refuses them.
    @Test("Setapp helper accepts each signed Setapp build; the direct helper refuses it",
          .enabled(if: !HelperCallerRequirementTests.signedSetappApps().isEmpty))
    func signedSetappBuildsMatchOnlySetappHelper() throws {
        for app in Self.signedSetappApps() {
            #expect(Self.bundleIdentifier(of: app) == Self.setappBundleID, "\(app.path) must be a Setapp build")
            #expect(try Self.helper("setappClientRequirement", accepts: app), "Setapp helper must accept \(app.path)")
            #expect(try !Self.helper("directClientRequirement", accepts: app), "direct helper must refuse \(app.path)")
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

    static func signedSetappApps() -> [URL] {
        (ProcessInfo.processInfo.environment["SANEHOSTS_REQUIREMENT_SETAPP_APPS"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0)) }
    }

    static func bundleIdentifier(of app: URL) -> String? {
        Bundle(url: app)?.bundleIdentifier
    }
}
