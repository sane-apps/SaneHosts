import Foundation
@testable import SaneHostsFeature
import Testing

/// Regression check for the shared-helper bug found on 16 Dec 2026: the direct and
/// Setapp builds both registered the daemon label `com.mrsane.SaneHostsHelper`.
/// launchd has one slot per label, so on a Mac that already had the released
/// direct app, the Setapp app saw that helper as "already enabled", never
/// registered its own, and was refused by it (the released helper accepts only
/// `com.mrsane.SaneHosts`). The Setapp build must ship and register its own helper
/// under its own label, Mach service and bundle ID, and the direct build must keep
/// exactly what it shipped.
struct HelperLabelSplitTests {
    static let directLabel = "com.mrsane.SaneHostsHelper"
    /// Setapp's rule for extra executables: `<app bundle ID>-setapp.<name>`.
    static let setappLabel = "com.mrsane.SaneHosts-setapp.SaneHostsHelper"
    static let helperExecutable = "Contents/MacOS/com.mrsane.SaneHostsHelper"

    /// "Copy LaunchDaemon Plist" phases in project.pbxproj.
    static let directCopyPhaseID = "A100000E00000000DEADBEEF"
    static let setappCopyPhaseID = "5E7A00000000000000000008"

    private static var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func read(_ relativePath: String) throws -> String {
        try String(contentsOf: projectRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// The source plist a target's "Copy LaunchDaemon Plist" phase copies into the app.
    static func copiedLaunchdPlist(phaseID: String) throws -> String {
        let project = try read("SaneHosts.xcodeproj/project.pbxproj")
        let start = try #require(project.range(of: "\(phaseID) /* Copy LaunchDaemon Plist */ = {"))
        let end = try #require(project.range(of: "\n\t\t};", range: start.upperBound ..< project.endIndex))
        let phase = String(project[start.upperBound ..< end.lowerBound])
        let script = try #require(phase.firstMatch(of: #/shellScript = "(.*)";/#)).output.1
        let copy = try #require(script.firstMatch(of: #/cp \\"\$\{SRCROOT\}/([^"\\]+\.plist)\\"/#))
        return String(copy.output.1)
    }

    static func launchdPlist(_ relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: projectRoot.appendingPathComponent(relativePath))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: Any])
    }

    static func xcconfigValue(_ key: String, in relativePath: String) throws -> String? {
        try read(relativePath)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("\(key) =") }
            .map { String($0.dropFirst(key.count + 2)).trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Setapp build: its own helper

    @Test("Setapp build registers its own launchd label, not the direct helper's")
    func setappBuildHasItsOwnLabel() throws {
        let plistPath = try Self.copiedLaunchdPlist(phaseID: Self.setappCopyPhaseID)
        let plist = try Self.launchdPlist(plistPath)
        #expect(plist["Label"] as? String == Self.setappLabel)
        #expect(plist["Label"] as? String != Self.directLabel)
        let machServices = try #require(plist["MachServices"] as? [String: Bool])
        #expect(machServices == [Self.setappLabel: true])
        #expect(plist["BundleProgram"] as? String == Self.helperExecutable)
        #expect(plist["RunAtLoad"] as? Bool == false)
        // SMAppService.daemon(plistName:) finds the plist by file name.
        #expect((plistPath as NSString).lastPathComponent == "\(Self.setappLabel).plist")
    }

    @Test("Setapp helper target signs with the Setapp helper bundle ID and listens on its label")
    func setappHelperIdentity() throws {
        #expect(try Self.xcconfigValue("PRODUCT_BUNDLE_IDENTIFIER", in: "Config/HelperSetapp.xcconfig") == Self.setappLabel)
        let source = try Self.read("SaneHostsHelper/main.swift")
        #expect(source.contains("static let setappMachServiceName = \"\(Self.setappLabel)\""))
        #expect(source.contains("static let directMachServiceName = \"\(Self.directLabel)\""))
        #expect(source.contains("NSXPCListener(machServiceName: HelperIdentity.machServiceName)"))
    }

    // MARK: - Direct build: unchanged

    @Test("Direct build still registers the label it shipped with")
    func directBuildUnchanged() throws {
        let plistPath = try Self.copiedLaunchdPlist(phaseID: Self.directCopyPhaseID)
        #expect(plistPath == "SaneHostsHelper/\(Self.directLabel).plist")
        let plist = try Self.launchdPlist(plistPath)
        #expect(plist["Label"] as? String == Self.directLabel)
        #expect(plist["MachServices"] as? [String: Bool] == [Self.directLabel: true])
        #expect(plist["BundleProgram"] as? String == Self.helperExecutable)
        #expect(try Self.xcconfigValue("PRODUCT_BUNDLE_IDENTIFIER", in: "Config/Helper.xcconfig") == Self.directLabel)
    }

    // MARK: - App side: each app connects to its own helper

    @Test("Setapp app connects to and registers the Setapp helper; the direct app keeps the direct helper")
    func appPicksItsOwnHelper() {
        let setapp = HostsHelperIdentity.forApp(bundleIdentifier: "com.mrsane.SaneHosts-setapp")
        #expect(setapp.machServiceName == Self.setappLabel)
        #expect(setapp.daemonPlistName == "\(Self.setappLabel).plist")
        #expect(setapp.machServiceName != HostsHelperIdentity.direct.machServiceName)

        let direct = HostsHelperIdentity.forApp(bundleIdentifier: "com.mrsane.SaneHosts")
        #expect(direct.machServiceName == Self.directLabel)
        #expect(direct.helperBundleID == Self.directLabel)
        #expect(direct.daemonPlistName == "com.mrsane.SaneHostsHelper.plist")
        // Anything else (tests, previews) behaves like the direct app did before.
        #expect(HostsHelperIdentity.forApp(bundleIdentifier: nil) == .direct)
        #expect(HostsHelperIdentity.forApp(bundleIdentifier: "com.apple.dt.xctest.tool") == .direct)
    }

    @Test("App-side identities match the shipped launchd plists")
    func appIdentityMatchesPlists() throws {
        for (identity, phase) in [(HostsHelperIdentity.direct, Self.directCopyPhaseID),
                                  (HostsHelperIdentity.setapp, Self.setappCopyPhaseID)] {
            let path = try Self.copiedLaunchdPlist(phaseID: phase)
            #expect((path as NSString).lastPathComponent == identity.daemonPlistName)
            let plist = try Self.launchdPlist(path)
            #expect(plist["Label"] as? String == identity.label)
            #expect(plist["MachServices"] as? [String: Bool] == [identity.machServiceName: true])
        }
    }
}
