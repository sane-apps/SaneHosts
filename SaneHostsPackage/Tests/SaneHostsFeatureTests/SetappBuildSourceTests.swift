import Foundation
import Testing

/// Pins the Setapp build setup: its own app target and scheme, its own bundle
/// ID, no Sparkle, no keychain access group, the Setapp key in the bundle, and a
/// direct target that never links the Setapp framework.
struct SetappBuildSourceTests {
    private static var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func read(_ relativePath: String) throws -> String {
        try String(contentsOf: projectRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private static func plist(_ relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: projectRoot.appendingPathComponent(relativePath))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    /// The text of one `isa = PBXNativeTarget` block, found by its name.
    private static func nativeTarget(named name: String, in project: String) throws -> String {
        let marker = "/* \(name) */ = {\n\t\t\tisa = PBXNativeTarget;"
        let start = try #require(project.range(of: marker))
        let end = try #require(project.range(of: "\n\t\t};", range: start.upperBound ..< project.endIndex))
        return String(project[start.lowerBound ..< end.upperBound])
    }

    @Test("Setapp xcconfig sets the Setapp identity, flag, entitlements and universal build, and clears Sparkle keys")
    func setappXCConfig() throws {
        let config = try Self.read("Config/Setapp.xcconfig")
        #expect(config.contains("#include \"Shared.xcconfig\""))
        #expect(config.contains("PRODUCT_BUNDLE_IDENTIFIER = com.mrsane.SaneHosts-setapp"))
        #expect(config.contains("CODE_SIGN_ENTITLEMENTS = SaneHosts/SaneHostsSetapp.entitlements"))
        #expect(config.contains("INFOPLIST_FILE = SaneHosts/Info-Setapp.plist"))
        #expect(config.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) SETAPP"))
        #expect(config.contains("PROVISIONING_PROFILE_SPECIFIER =\n"))
        #expect(config.contains("ARCHS = $(ARCHS_STANDARD)"))
        #expect(config.contains("ONLY_ACTIVE_ARCH = NO"))
        for key in ["SUFeedURL", "SUEnableAutomaticChecks", "SUPublicEDKey"] {
            #expect(config.contains("INFOPLIST_KEY_\(key) =\n"))
        }

        let helperConfig = try Self.read("Config/HelperSetapp.xcconfig")
        #expect(helperConfig.contains("#include \"Helper.xcconfig\""))
        #expect(helperConfig.contains("ARCHS = $(ARCHS_STANDARD)"))
    }

    @Test("Setapp entitlements equal the direct ones minus the keychain access group")
    func setappEntitlements() throws {
        var direct = try Self.plist("Config/SaneHosts.entitlements")
        let setapp = try Self.plist("SaneHosts/SaneHostsSetapp.entitlements")
        #expect(direct.removeValue(forKey: "keychain-access-groups") != nil)
        #expect(setapp["keychain-access-groups"] == nil)
        #expect(NSDictionary(dictionary: direct).isEqual(to: setapp))
    }

    @Test("Setapp Info.plist has no Sparkle keys and declares the Setapp channel, architectures and update policy")
    func setappInfoPlist() throws {
        let info = try Self.plist("SaneHosts/Info-Setapp.plist")
        #expect(info.keys.allSatisfy { !$0.hasPrefix("SU") })
        #expect(info["SaneDistributionChannel"] as? String == "setapp")
        #expect(info["MPSupportedArchitectures"] as? [String] == ["arm64", "x86_64"])
        let policy = try #require(info["NSUpdateSecurityPolicy"] as? [String: Any])
        let allow = try #require(policy["AllowProcesses"] as? [String: [String]])
        #expect(allow["MEHY5QF425"] == ["com.setapp.DesktopClient.SetappAgent"])
        #expect(info["NSAppleEventsUsageDescription"] != nil)
    }

    @Test("Setapp target links Setapp, not Sparkle; direct target links Sparkle, not Setapp")
    func targetsLinkTheRightFrameworks() throws {
        let project = try Self.read("SaneHosts.xcodeproj/project.pbxproj")
        let setappTarget = try Self.nativeTarget(named: "SaneHostsSetapp", in: project)
        let directTarget = try Self.nativeTarget(named: "SaneHosts", in: project)

        #expect(setappTarget.contains("/* Setapp */"))
        #expect(setappTarget.contains("/* SaneHostsFeature */"))
        #expect(setappTarget.contains("/* Embed Helper */"))
        #expect(setappTarget.contains("/* Copy LaunchDaemon Plist */"))
        #expect(setappTarget.contains("/* Copy Setapp Public Key */"))
        #expect(!setappTarget.contains("Sparkle"))

        #expect(directTarget.contains("/* Sparkle */"))
        #expect(!directTarget.contains("Setapp"))

        #expect(project.contains("repositoryURL = \"https://github.com/MacPaw/Setapp-framework.git\";"))
        #expect(project.contains("baseConfigurationReferenceRelativePath = Setapp.xcconfig;"))
        #expect(project.contains("baseConfigurationReferenceRelativePath = HelperSetapp.xcconfig;"))
        #expect(project.contains("$(SRCROOT)/Setapp/setappPublicKey.pem"))
    }

    @Test("Setapp-only files stay out of the direct app, and Sparkle UI stays out of the Setapp app")
    func membershipExceptions() throws {
        let project = try Self.read("SaneHosts.xcodeproj/project.pbxproj")
        let directMarker = "/* Exceptions for \"SaneHosts\" folder in \"SaneHosts\" target */ = {"
        let setappMarker = "/* Exceptions for \"SaneHosts\" folder in \"SaneHostsSetapp\" target */ = {"
        let directStart = try #require(project.range(of: directMarker))
        let directBlock = project[directStart.upperBound...].prefix(while: { $0 != "}" })
        let setappStart = try #require(project.range(of: setappMarker))
        let setappBlock = project[setappStart.upperBound...].prefix(while: { $0 != "}" })

        #expect(directBlock.contains("\"Info-Setapp.plist\""))
        #expect(directBlock.contains("SaneHostsSetapp.entitlements"))
        #expect(setappBlock.contains("SaneSparkleRow.swift"))
        #expect(setappBlock.contains("Info.plist"))
    }

    @Test("SaneHostsSetapp scheme archives the Setapp target in Release-Setapp")
    func setappScheme() throws {
        let scheme = try Self.read("SaneHosts.xcodeproj/xcshareddata/xcschemes/SaneHostsSetapp.xcscheme")
        #expect(scheme.contains("BlueprintName = \"SaneHostsSetapp\""))
        #expect(scheme.contains("<ArchiveAction\n      buildConfiguration = \"Release-Setapp\""))
    }

    /// 5.6.0 (11 Dec 2026): needs hardened runtime and a team ID on release builds,
    /// and quits ad-hoc signed Debug builds. Both SaneHosts builds are Developer ID.
    @Test("Package.resolved pins Setapp 5.6.0 at its tagged commit", arguments: [
        "SaneHosts.xcworkspace/xcshareddata/swiftpm/Package.resolved",
        "SaneHosts.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    ])
    func setappPinned(path: String) throws {
        let resolved = try Self.read(path)
        #expect(resolved.contains("\"identity\" : \"setapp-framework\""))
        #expect(resolved.contains("\"version\" : \"5.6.0\""))
        #expect(resolved.contains("\"revision\" : \"0eac0416f4fddf8cd8b879e0a432012886ac0eb8\""))
        let project = try Self.read("SaneHosts.xcodeproj/project.pbxproj")
        #expect(project.contains("repositoryURL = \"https://github.com/MacPaw/Setapp-framework.git\";\n\t\t\trequirement = {\n\t\t\t\tkind = upToNextMajorVersion;\n\t\t\t\tminimumVersion = 5.6.0;"))
    }

    @Test("App source keeps Sparkle and the trial out of the Setapp build and reports Setapp usage")
    func appSourceSetappGuards() throws {
        let app = try Self.read("SaneHosts/SaneHostsApp.swift")
        let settings = try Self.read("SaneHosts/SettingsView.swift")

        #expect(app.contains("#if SETAPP\n    import Setapp\n#else\n    import Sparkle\n#endif"))
        #expect(app.contains("purchaseBackend: .setapp"))
        #expect(app.contains("KeychainService(service: \"com.mrsane.SaneHosts-setapp\")"))
        #expect(app.contains("SetappManager.shared.reportUsageEvent(.userInteraction)"))
        #expect(app.contains("SetappManager.shared.showReleaseNotesWindowIfNeeded()"))
        #expect(app.contains("#if !DEBUG && !SETAPP\n            SaneApplicationMover"))
        #expect(app.contains("#if SETAPP\n            features.removeFirst()\n        #endif"))
        #expect(app.contains("#if !SETAPP\n\n    // MARK: - Sparkle Check for Updates"))

        #expect(settings.contains("#if !SETAPP\n    import Sparkle\n#endif"))
        let sparkleRow = try #require(settings.range(of: "SaneSparkleRow("))
        let guardBefore = try #require(settings.range(of: "#if !SETAPP", options: .backwards, range: settings.startIndex ..< sparkleRow.lowerBound))
        let endAfter = try #require(settings.range(of: "#endif", range: sparkleRow.upperBound ..< settings.endIndex))
        #expect(!settings[guardBefore.upperBound ..< sparkleRow.lowerBound].contains("#endif"))
        #expect(endAfter.lowerBound > sparkleRow.upperBound)
    }

    @Test("No channel sends usage pings or stores ping markers (owner, 17 Dec 2026)")
    func noChannelSendsUsagePings() throws {
        // Usage events are off in direct, App Store and Setapp builds alike. The pinned SaneUI
        // (389ec1f or later) makes EventTracker a no-op; the app must not call it or keep markers.
        let root = Self.projectRoot
        var checked = 0
        for folder in ["SaneHosts", "SaneHostsHelper", "SaneHostsPackage/Sources"] {
            let dir = root.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(!text.contains("EventTracker"), "\(file.lastPathComponent)")
                #expect(!text.contains("dist.saneapps.com"), "\(file.lastPathComponent)")
                #expect(!text.contains("api/event"), "\(file.lastPathComponent)")
                checked += 1
            }
        }
        #expect(checked > 20)
        #expect(try Self.read("SaneHostsPackage/Package.swift").contains("revision: \"643f8a89adb5b599e37d1d31495d5f221373c6f3\""))
    }

    @Test("Setapp build number is ahead of the in-review build 1130")
    func setappBuildNumberBumped() throws {
        let config = try Self.read("Config/Setapp.xcconfig")
        #expect(config.contains("CURRENT_PROJECT_VERSION = 1131"))
    }

    @Test("Setapp public key is committed")
    func setappPublicKeyPresent() throws {
        let key = Self.projectRoot.appendingPathComponent("Setapp/setappPublicKey.pem")
        let attributes = try FileManager.default.attributesOfItem(atPath: key.path)
        #expect((attributes[.size] as? Int ?? 0) > 500)
    }
}
