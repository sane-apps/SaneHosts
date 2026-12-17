import Foundation
import Testing

@MainActor
struct DirectSupportTests {
    private var projectRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// The Donate copy is compiled into the direct app target only (the Setapp
    /// build must not carry a GitHub Sponsors link), so this reads its source.
    @Test("Direct build supplies the Donate copy the About screen shows")
    func directBuildSuppliesDonateSupportCopy() throws {
        let supportSource = try String(
            contentsOf: projectRoot.appendingPathComponent("SaneHosts/DirectDistributionSupport.swift"),
            encoding: .utf8
        )
        #expect(supportSource.contains("SaneDirectSupportCopy.current = SaneDirectSupportCopy("))
        #expect(supportSource.contains("aboutRowTitle: \"Donate\""))
        #expect(supportSource.contains("buttonTitle: \"Donate\""))
        #expect(supportSource.contains("buttonHelp: \"Donate on GitHub Sponsors\""))
        #expect(supportSource.contains("accessibilityLabel: \"Donate\""))
        #expect(supportSource.contains("URL(string: \"https://github.com/sponsors/MrSaneApps\")!"))
    }

    @Test("Shared package carries no GitHub Sponsors link, so the Setapp binary cannot inherit one")
    func sharedPackageHasNoSponsorsLink() throws {
        let sources = projectRoot.appendingPathComponent("SaneHostsPackage/Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("github.com/sponsors"), "\(file.lastPathComponent) must not carry the Sponsors link")
        }
    }

    @Test("Direct launch installs the Donate copy before anything else")
    func directLaunchInstallsDonateSupportCopy() throws {
        let appSource = try String(
            contentsOf: projectRoot.appendingPathComponent("SaneHosts/SaneHostsApp.swift"),
            encoding: .utf8
        )
        let supportSource = try String(
            contentsOf: projectRoot.appendingPathComponent("SaneHosts/DirectDistributionSupport.swift"),
            encoding: .utf8
        )
        let afterLaunch = appSource.components(separatedBy: "func applicationDidFinishLaunching").dropFirst().first ?? ""
        let launchBody = afterLaunch.components(separatedBy: "\n    private func ").first ?? ""
        let guardAt = try #require(launchBody.range(of: "#if !APP_STORE && !SETAPP"))
        let installAt = try #require(launchBody.range(of: "SaneHostsDirectSupport.install()"))
        let moverAt = try #require(launchBody.range(of: "SaneApplicationMover.moveToApplicationsFolderIfNeeded"))

        #expect(guardAt.lowerBound < installAt.lowerBound)
        #expect(installAt.lowerBound < moverAt.lowerBound)
        #expect(supportSource.hasPrefix("#if os(macOS) && !APP_STORE && !SETAPP"))
    }
}
