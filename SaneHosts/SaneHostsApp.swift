import AppKit
import os
import SaneHostsFeature
import ServiceManagement
import SwiftUI
#if SETAPP
    import Setapp
#else
    import Sparkle
#endif

#if SANEHOSTS_UI_TEST
    /// Only the dedicated UI host can substitute this offline transport.
    /// Count requests in its own test folder without logging customer URLs.
    private final class BlocklistProbe: URLProtocol, @unchecked Sendable {
        static let session: URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [BlocklistProbe.self]
            config.urlCache = nil
            return URLSession(configuration: config)
        }()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let path = ProcessInfo.processInfo.environment["SANEHOSTS_FIXTURE_STORAGE"],
                  let url = request.url, let method = request.httpMethod, let client,
                  URL(fileURLWithPath: path).lastPathComponent.hasPrefix("sanehosts-fixture-")
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            do {
                let probes = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Probes")
                try Data(method.utf8).write(to: probes.appendingPathComponent(UUID().uuidString), options: .withoutOverwriting)
                guard method == "HEAD",
                      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                else { throw URLError(.notConnectedToInternet) }
                client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocolDidFinishLoading(self)
            } catch {
                client.urlProtocol(self, didFailWithError: error)
            }
        }
    }
#endif

// MARK: - Notifications

extension Notification.Name {
    static let openSettings = Notification.Name("openSettings")
    static let openMainWindow = Notification.Name("openMainWindow")
    static let showSettingsTab = Notification.Name("showSettingsTab")
}

// MARK: - Window Action Storage

/// Stores the openWindow action so it can be called from MenuBarExtra
@MainActor
final class WindowActionStorage {
    static let shared = WindowActionStorage()
    var openWindow: OpenWindowAction?

    private func mainWindow() -> NSWindow? {
        NSApp.windows.first(where: {
            $0.canBecomeMain &&
                $0.contentView != nil &&
                $0.identifier?.rawValue.contains("main") == true
        })
    }

    /// Bring existing main window to front, or create one if none exists
    @MainActor func showMainWindow(using overrideAction: OpenWindowAction? = nil) {
        if let window = mainWindow() {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        } else {
            (overrideAction ?? openWindow)?(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Undo a close-button lock left behind when cached license state replaces
    /// the shared license gate with the normal SaneHosts workspace.
    @MainActor func restoreMainWindowCloseControl() {
        SaneHostsWindowPolicy.restoreCloseControl(for: mainWindow())
    }
}

@MainActor
final class SettingsActionStorage {
    static let shared = SettingsActionStorage()
    var openSettings: (() -> Void)?

    func capture(_ action: OpenSettingsAction) {
        openSettings = {
            action()
        }
    }

    func showSettings(tab: SaneHostsSettingsTab? = nil) {
        if let openSettings {
            openSettings()
        } else {
            NotificationCenter.default.post(name: .openSettings, object: nil)
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }

        if let tab {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .showSettingsTab, object: tab)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum SaneHostsRuntimeEnvironment {
    static let customerUIFixtureKey = "SANEHOSTS_CUSTOMER_UI_FIXTURE"
    static let customerUIWelcomeKey = "SANEHOSTS_CUSTOMER_UI_WELCOME"

    static var isCustomerUIFixture: Bool {
        ProcessInfo.processInfo.environment[customerUIFixtureKey] == "1"
    }

    static func showDockIcon(hideDockIcon: Bool) -> Bool {
        isCustomerUIFixture ? true : !hideDockIcon
    }

    /// Mid-sweep relaunches must skip Welcome or later AX steps hit the gate again.
    static var shouldPresentFixtureWelcome: Bool {
        isCustomerUIFixture &&
            ProcessInfo.processInfo.environment[customerUIWelcomeKey] == "1"
    }
}

@MainActor
private struct AppleScriptHostsWriteFallback: HostsPrivilegedWriteFallback {
    func writeHostsFile(_ plan: HostsWritePlan) async throws -> HostsPrivilegedWriteResult {
        do {
            try HostsContentValidator.validate(plan.content, keeping: plan.linesAlreadyThere)
        } catch {
            throw HostsServiceError.invalidContent
        }

        let newFile = try privateTemporaryFile(Data(plan.content.utf8))
        defer { try? FileManager.default.removeItem(at: newFile) }
        let expectedFile = try plan.replacing.map(privateTemporaryFile)
        defer { expectedFile.map { try? FileManager.default.removeItem(at: $0) } }

        // The hosts file is swapped in whole, and only if it is still the one that was read.
        let swap = HostsPasswordRoute.command(newFile: newFile.path, expectedFile: expectedFile?.path)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let script = """
        set applyResult to do shell script "\(swap); if /usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder; then /usr/bin/printf dns-refreshed; else /usr/bin/printf dns-refresh-failed; fi" with administrator privileges
        return applyResult
        """

        let result = await runAppleScript(script)

        if !result.success {
            switch result.errorNumber {
            case -128:
                // AppleScript's "User canceled": the person closed the
                // password prompt, which must stay quiet like any other cancel.
                throw HostsServiceError.userCancelled
            case HostsPasswordRoute.changedMeanwhileCode:
                throw HostsServiceError.changedMeanwhile
            case HostsPasswordRoute.backupFailedCode:
                throw HostsServiceError.copyFailed("the first copy could not be made")
            default:
                throw HostsServiceError.writePermissionDenied(result.error ?? "Unknown error")
            }
        }

        return HostsPrivilegedWriteResult(didRefreshDNSCache: result.output == "dns-refreshed")
    }

    private func privateTemporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sanehosts-\(UUID().uuidString).hosts")
        guard url.path.allSatisfy({ $0.isASCII && !$0.isNewline }) else {
            throw HostsServiceError.tempFileWriteFailed("Temp path contains unsafe characters")
        }
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw HostsServiceError.tempFileWriteFailed(error.localizedDescription)
        }
        return url
    }

    private func runAppleScript(_ script: String) async -> (success: Bool, output: String?, error: String?, errorNumber: Int?) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                guard let appleScript = NSAppleScript(source: script) else {
                    continuation.resume(returning: (false, nil, "Could not prepare privileged operation", nil))
                    return
                }
                let descriptor = appleScript.executeAndReturnError(&error)

                if let error {
                    let errorMessage = error[NSAppleScript.errorMessage] as? String ?? "Unknown error"
                    let errorNumber = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                    continuation.resume(returning: (false, nil, errorMessage, errorNumber))
                } else {
                    continuation.resume(returning: (true, descriptor.stringValue, nil, nil))
                }
            }
        }
    }
}

#if SANEHOSTS_UI_TEST
    /// This host only exists under Xcode's Test action. It must never open,
    /// migrate or change a customer's login or license.
    private struct FixtureKeychain: KeychainServiceProtocol {
        func bool(forKey _: String) throws -> Bool? { nil }
        func string(forKey _: String) throws -> String? { nil }
        func set(_: Bool, forKey _: String) throws {}
        func set(_: String, forKey _: String) throws {}
        func delete(_: String) throws {}
    }
#endif

private struct ExpiredTrialGate: View {
    let licenseService: LicenseService
    @State private var outcome: TrialExpiryProtection.Outcome?
    @State private var attempt = 0

    private var detail: String {
        switch outcome {
        case nil: "Turning off protection…"
        case .off: "Protection is off. Buy once to turn it back on."
        case .retry: "Protection may still be on. Try turning it off again."
        case .skipped: "Buy once to keep using SaneHosts."
        }
    }

    var body: some View {
        LicenseGateView(
            licenseService: licenseService,
            appIcon: "network.badge.shield.half.filled",
            expiredDetail: detail
        )
        .safeAreaInset(edge: .bottom) {
            if outcome == .retry {
                Button("Retry Turning Off Protection") {
                    outcome = nil
                    attempt += 1
                }
                .buttonStyle(.borderedProminent)
                .padding(.bottom, 16)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: attempt) {
            outcome = await TrialExpiryProtection.deactivateIfNeeded(
                licenseService: licenseService,
                store: ProfileStore.shared
            )
        }
    }
}

@main
struct SaneHostsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #if !SETAPP
        private let updaterController: SPUStandardUpdaterController?
        private let updaterDelegate = SaneHostsUpdaterDelegate()
        private let updateEligibility: SaneUpdateEligibility
    #endif
    @AppStorage("hideDockIcon") private var hideDockIcon = !SaneBackgroundAppDefaults.showDockIcon
    @AppStorage("hasSeenWelcome") private var hasSeenWelcome = false
    @AppStorage("hasSeenWelcomeGate") private var hasSeenWelcomeGate = false
    @StateObject private var menuBarStore = MenuBarProfileStore()
    @State private var customerUIWelcomeGatePresented = SaneHostsRuntimeEnvironment.shouldPresentFixtureWelcome
    #if SANEHOSTS_UI_TEST
        @State private var licenseService = LicenseService(
            appName: "SaneHosts",
            checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanehosts"),
            keychain: FixtureKeychain(),
            proTrial: .init(storageKeyPrefix: "sanehosts.pro_trial")
        )
    #elseif SETAPP
        /// Setapp manages access and updates. The Setapp build has no
        /// keychain-access-groups entitlement, so its keychain service has no
        /// access group and its own name, apart from the direct build's items.
        @State private var licenseService = LicenseService(
            appName: "SaneHosts",
            purchaseBackend: .setapp,
            keychain: KeychainService(service: "com.mrsane.SaneHosts-setapp")
        )
    #else
        @State private var licenseService = LicenseService(
            appName: "SaneHosts",
            checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanehosts"),
            keychain: SaneHostsLicenseKeychain.makeService(),
            proTrial: .init(storageKeyPrefix: "sanehosts.pro_trial")
        )
    #endif

    /// Paid features listed on the welcome screen. The Setapp build has no
    /// trial, so it leaves out the trial line.
    private static let welcomeProFeatures: [(icon: String, text: String)] = {
        var features: [(icon: String, text: String)] = [
            ("checkmark", "Use all features for 14 days"),
            ("doc.on.doc", "Unlimited profiles"),
            ("arrow.down.circle", "Downloadable presets"),
            ("arrow.triangle.merge", "Merge profiles"),
            ("checklist", "Bulk enable/disable"),
            ("square.and.arrow.down", "Import from file/URL"),
            ("plus.square.on.square", "Duplicate profiles")
        ]
        #if SETAPP
            features.removeFirst()
        #endif
        return features
    }()

    init() {
        #if SANEHOSTS_UI_TEST
            guard SaneHostsRuntimeEnvironment.isCustomerUIFixture,
                  Bundle.main.bundleIdentifier == "com.mrsane.SaneHosts.UITestHost" else {
                fatalError("The UI test host requires a private SaneHosts fixture.")
            }
        #endif
        #if !SETAPP
            updateEligibility = SaneUpdateEligibility.resolve(
                bundleIdentifier: Bundle.main.bundleIdentifier,
                releaseBundleIdentifier: "com.mrsane.SaneHosts",
                bundlePath: Bundle.main.bundlePath
            )
            if !SaneHostsRuntimeEnvironment.isCustomerUIFixture, updateEligibility.canUseInAppUpdates {
                updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: updaterDelegate, userDriverDelegate: nil)
                AppDelegate.updater = updaterController?.updater
            } else {
                updaterController = nil
                AppDelegate.updater = nil
            }
            AppDelegate.updateEligibility = updateEligibility
        #endif
        if !SaneHostsRuntimeEnvironment.isCustomerUIFixture {
            UserDefaults.standard.set(300, forKey: "NSInitialToolTipDelay")
        }
    }

    private var welcomeGatePresentation: Binding<Bool> {
        Binding(
            get: {
                if SaneHostsRuntimeEnvironment.isCustomerUIFixture {
                    return customerUIWelcomeGatePresented
                }
                return !hasSeenWelcomeGate
            },
            set: { isPresented in
                if SaneHostsRuntimeEnvironment.isCustomerUIFixture {
                    customerUIWelcomeGatePresented = isPresented
                } else if !isPresented {
                    hasSeenWelcomeGate = true
                    hasSeenWelcome = true
                }
            }
        )
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            Group {
                if licenseService.hasExpiredProTrial {
                    ExpiredTrialGate(licenseService: licenseService)
                } else {
                    ContentView(licenseService: licenseService)
                        #if SANEHOSTS_UI_TEST
                            .environment(\.blocklistSession, BlocklistProbe.session)
                        #endif
                        .modifier(SettingsLauncher())
                        .modifier(SettingsActionCapture())
                        .modifier(WindowActionCapture())
                        .saneWindowContentSize(CGSize(width: 900, height: 650), hugging: false)
                        // SwiftUI resets the window's own minimum, so state it on the content too.
                        .frame(minWidth: 860, minHeight: 620)
                        .onAppear {
                            // LicenseGateView locks the close control asynchronously.
                            // Restore it after normal content wins the next main-loop turn.
                            DispatchQueue.main.async {
                                WindowActionStorage.shared.restoreMainWindowCloseControl()
                            }
                        }
                        .preferredColorScheme(.dark)
                        .sheet(isPresented: welcomeGatePresentation) {
                            WelcomeGateView(
                                appName: "SaneHosts",
                                appIcon: "network.badge.shield.half.filled",
                                freeFeatures: [
                                    ("shield.fill", "1 Essentials profile"),
                                    ("plus.circle", "Add/edit/delete host entries"),
                                    ("arrow.triangle.2.circlepath", "Toggle entries on/off"),
                                    ("network", "DNS cache flush")
                                ],
                                proFeatures: Self.welcomeProFeatures,
                                licenseService: licenseService,
                                // The licence turns on just after launch (always in Setapp); that is
                                // not a purchase, so it must not close the welcome by itself.
                                autoDismissOnPro: false
                            )
                        }
                }
            }
            .onAppear {
                licenseService.checkCachedLicense()
                if !SaneHostsRuntimeEnvironment.isCustomerUIFixture, !hasSeenWelcome, SaneBackgroundAppDefaults.launchAtLogin {
                    SaneLoginItemPolicy.scheduleDefaultLaunchAtLoginPrompt(appName: "SaneHosts")
                }
            }
        }
        .defaultSize(width: 900, height: 650)
        .windowStyle(.automatic)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            #if SETAPP
                SaneHostsAppCommands()
            #else
                SaneHostsAppCommands(updater: updaterController?.updater, updateEligibility: updateEligibility)
            #endif
        }
        .onChange(of: hideDockIcon) { _, newValue in
            SaneActivationPolicy.applyPolicy(showDockIcon: SaneHostsRuntimeEnvironment.showDockIcon(hideDockIcon: newValue))
        }

        Settings {
            #if SETAPP
                SaneHostsSettingsView(licenseService: licenseService)
                    .preferredColorScheme(.dark)
            #else
                SaneHostsSettingsView(updater: updaterController?.updater, updateEligibility: updateEligibility, licenseService: licenseService)
                    .preferredColorScheme(.dark)
            #endif
        }
        .defaultSize(
            width: 640,
            height: 420
        )
        .windowResizability(.contentSize)

        MenuBarExtra("SaneHosts", systemImage: menuBarStore.activeProfile != nil ? "network.badge.shield.half.filled" : "network") {
            MenuBarMenuContent(store: menuBarStore, licenseService: licenseService)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct SaneHostsAppCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    #if !SETAPP
        let updater: SPUUpdater?
        let updateEligibility: SaneUpdateEligibility
    #endif

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Profile") {
                openMainWindowThen {
                    NotificationCenter.default.post(name: .showNewProfileSheet, object: nil)
                }
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Import Blocklist...") {
                openMainWindowThen {
                    NotificationCenter.default.post(name: .showImportSheet, object: nil)
                }
            }
            .keyboardShortcut("i", modifiers: .command)
        }

        #if !SETAPP
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updater, updateEligibility: updateEligibility)
            }
        #endif

        CommandGroup(replacing: .help) {
            Button("Show Tutorial") {
                openMainWindowThen {
                    TutorialState.shared.resetTutorial()
                    TutorialState.shared.startTutorial()
                }
            }
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button(ProtectionUXCopy.turnOffActionTitle) {
                Task { @MainActor in
                    do {
                        if let warning = try await ProtectionController.deactivate() {
                            showAlert("Protection Is Off", warning)
                        }
                    } catch {
                        if let message = HostsServiceError.actionErrorMessage(
                            for: error,
                            action: "Couldn’t turn off protection"
                        ) {
                            showAlert("Protection Is Still On", message)
                        }
                    }
                }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        }
    }

    /// The command works with every window closed, so the alert stands alone.
    @MainActor
    private func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func openMainWindowThen(_ action: @escaping @MainActor () -> Void) {
        WindowActionStorage.shared.showMainWindow(using: openWindow)
        DispatchQueue.main.async {
            action()
        }
    }
}

// MARK: - Settings Launcher Modifier

struct SettingsLauncher: ViewModifier {
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .openSettings)) { _ in
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

struct SettingsActionCapture: ViewModifier {
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content
            .onAppear {
                SettingsActionStorage.shared.capture(openSettings)
            }
    }
}

// MARK: - Window Action Capture Modifier

struct WindowActionCapture: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onAppear {
                WindowActionStorage.shared.openWindow = openWindow
            }
    }
}

// MARK: - App Delegate for Dock Menu

class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "AppDelegate")
    #if !SETAPP
        weak static var updater: SPUUpdater?
        static var updateEligibility: SaneUpdateEligibility = .notInstalledInApplications
    #endif

    /// macOS refuses Quit while a sheet is open, so Cmd-Q, logout and update restarts were blocked.
    private func allowQuitWhileSheetIsOpen() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidUpdate(_:)),
            name: NSWindow.didUpdateNotification,
            object: nil
        )
    }

    /// Clearing this once as the sheet opens is not enough: macOS switches it back on
    /// about two seconds later for a confirmation question.
    @objc private func windowDidUpdate(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.isSheet, window.preventsApplicationTerminationWhenModal else { return }
        window.preventsApplicationTerminationWhenModal = false
    }

    func applicationDidFinishLaunching(_: Notification) {
        if SaneHostsRuntimeEnvironment.isCustomerUIFixture {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            allowQuitWhileSheetIsOpen()
            SaneActivationPolicy.applyInitialPolicy(showDockIcon: SaneHostsRuntimeEnvironment.showDockIcon(hideDockIcon: false))
            return
        }
        #if !APP_STORE && !SETAPP
            SaneHostsDirectSupport.install()
        #endif
        NSApp.appearance = NSAppearance(named: .darkAqua)
        allowQuitWhileSheetIsOpen()
        // Move to /Applications if running from Downloads (direct Release only;
        // Setapp installs and moves its own apps)
        #if !DEBUG && !SETAPP
            SaneApplicationMover.moveToApplicationsFolderIfNeeded(prompt: .init(
                messageText: "Move to Applications?",
                informativeText: "{appName} works best from your Applications folder. Move it there now? You may be asked for your password.",
                moveButtonTitle: "Move to Applications",
                cancelButtonTitle: "Not Now"
            ))
        #endif
        HostsPrivilegedWriteFallbackRegistry.install(AppleScriptHostsWriteFallback())

        let hideDockIcon = UserDefaults.standard.object(forKey: "hideDockIcon") as? Bool ?? !SaneBackgroundAppDefaults.showDockIcon
        SaneActivationPolicy.applyInitialPolicy(showDockIcon: SaneHostsRuntimeEnvironment.showDockIcon(hideDockIcon: hideDockIcon))

        registerHelperDaemon()
        BlocklistAutoUpdater.shared.start()
        #if SETAPP
            SetappManager.shared.showReleaseNotesWindowIfNeeded()
        #endif
    }

    private func registerHelperDaemon() {
        let daemon = SMAppService.daemon(plistName: HostsHelperConstants.daemonPlistName)
        switch daemon.status {
        case .enabled:
            logger.info("Helper daemon already enabled")
            return
        case .requiresApproval:
            logger.info("Helper daemon requires user approval in System Settings")
            SMAppService.openSystemSettingsLoginItems()
            return
        default:
            break
        }
        do {
            try daemon.register()
            logger.info("Helper daemon registered successfully")
            if daemon.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            logger.warning("Failed to register helper daemon: \(error.localizedDescription)")
        }
    }

    func applicationDockMenu(_: NSApplication) -> NSMenu? {
        let menu = NSMenu()

        menu.addItem(SaneStandardMenu.openAppItem(
            appName: "SaneHosts",
            target: self,
            action: #selector(openMainWindow)
        ))

        menu.addItem(NSMenuItem.separator())

        SaneStandardMenu.addCoreUtilityItems(
            to: menu,
            appName: "SaneHosts",
            target: self,
            settingsAction: #selector(openSettings),
            licenseAction: #selector(openLicense),
            checkForUpdatesAction: directUpdateAction,
            configureCheckForUpdates: directUpdateConfigurator,
            aboutAndBugReportAction: #selector(openAbout),
            quitAction: #selector(quit),
            settingsKeyEquivalent: ""
        )

        return menu
    }

    @MainActor @objc func openSettings() {
        SettingsActionStorage.shared.showSettings()
    }

    @MainActor @objc func openLicense() {
        SettingsActionStorage.shared.showSettings(tab: .license)
    }

    @MainActor @objc func openAbout() {
        SettingsActionStorage.shared.showSettings(tab: .about)
    }

    @objc func openMainWindow() {
        Task { @MainActor in
            WindowActionStorage.shared.showMainWindow()
        }
    }

    /// Setapp delivers updates, so the Setapp build has no Check for Updates item.
    private var directUpdateAction: Selector? {
        #if SETAPP
            return nil
        #else
            return #selector(checkForUpdates)
        #endif
    }

    private var directUpdateConfigurator: ((NSMenuItem) -> Void)? {
        #if SETAPP
            return nil
        #else
            return { [weak self] item in
                self?.configureUpdateItem(item)
            }
        #endif
    }

    #if !SETAPP
        private func configureUpdateItem(_ item: NSMenuItem) {
            let canUpdate = Self.updateEligibility.canUseInAppUpdates && Self.updater != nil
            item.isEnabled = canUpdate
            item.toolTip = canUpdate ? nil : Self.updateEligibility.userFacingStatus
        }

        @objc func checkForUpdates() {
            guard Self.updateEligibility.canUseInAppUpdates, let updater = AppDelegate.updater else {
                NSSound.beep()
                return
            }
            updater.checkForUpdates()
        }
    #endif

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

// MARK: - Menu Bar Profile Store

@MainActor
class MenuBarProfileStore: ObservableObject {
    @Published var profiles: [Profile] = []
    @Published var activeProfile: Profile?
    @Published var lastError: String?
    private var notificationObserver: NSObjectProtocol?

    init() {
        Task { await refresh() }
        notificationObserver = NotificationCenter.default.addObserver(
            forName: .profileStoreDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncFromSharedStore()
            }
        }
    }

    deinit {
        if let observer = notificationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func syncFromSharedStore() {
        let shared = ProfileStore.shared
        if profiles != shared.profiles || activeProfile?.id != shared.activeProfile?.id {
            profiles = shared.profiles
            activeProfile = shared.activeProfile
        }
        lastError = shared.error?.localizedDescription
    }

    func refresh() async {
        let shared = ProfileStore.shared
        if ProfileStoreBootstrapPolicy.shouldLoad(
            profileCount: shared.profiles.count,
            isLoading: shared.isLoading
        ) {
            await shared.load()
        }
        syncFromSharedStore()
    }

    func activateProfile(_ profile: Profile) async {
        do {
            lastError = nil
            let warning = try await ProtectionController.activate(profile)
            syncFromSharedStore()
            if let warning {
                lastError = warning
            }
        } catch {
            lastError = HostsServiceError.actionErrorMessage(
                for: error,
                action: "Couldn’t activate \(profile.name)"
            )
        }
    }

    func deactivateProfile() async {
        do {
            lastError = nil
            let warning = try await ProtectionController.deactivate()
            syncFromSharedStore()
            if let warning {
                lastError = warning
            }
        } catch {
            lastError = HostsServiceError.actionErrorMessage(
                for: error,
                action: "Couldn’t turn off protection"
            )
        }
    }
}

struct MenuBarMenuContent: View {
    @ObservedObject var store: MenuBarProfileStore
    var licenseService: LicenseService
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if licenseService.hasExpiredProTrial {
                Button("Trial ended — Buy SaneHosts") {
                    WindowActionStorage.shared.showMainWindow(using: openWindow)
                }
                Divider()
            }

            if let active = store.activeProfile {
                Button("🟢 Active: \(active.name)") {
                    WindowActionStorage.shared.showMainWindow(using: openWindow)
                }
                Button(ProtectionUXCopy.turnOffActionTitle) {
                    Task { await store.deactivateProfile() }
                }
            } else {
                Button("🔴 No Active Profile") {
                    WindowActionStorage.shared.showMainWindow(using: openWindow)
                }
            }

            if let lastError = store.lastError {
                Text(lastError)
            }

            Divider()

            Section("Profiles") {
                ForEach(store.profiles) { profile in
                    // A toggle gets the menu's own tick; an image in the label is not drawn.
                    Toggle(profile.name, isOn: Binding(
                        get: { store.activeProfile?.id == profile.id },
                        set: { _ in
                            if licenseService.hasExpiredProTrial {
                                WindowActionStorage.shared.showMainWindow(using: openWindow)
                            } else {
                                Task { await store.activateProfile(profile) }
                            }
                        }
                    ))
                }
            }

            Divider()

            Button("Open SaneHosts") {
                WindowActionStorage.shared.showMainWindow(using: openWindow)
            }
            .keyboardShortcut("o")

            Button(SaneStandardMenu.settingsTitle) {
                SettingsActionStorage.shared.showSettings()
            }
            .keyboardShortcut(",")

            Button(SaneStandardMenu.licenseTitle) {
                SettingsActionStorage.shared.showSettings(tab: .license)
            }

            Button(SaneStandardMenu.aboutAndBugReportTitle) {
                SettingsActionStorage.shared.showSettings(tab: .about)
            }

            #if !SETAPP
                Button(SaneStandardMenu.checkForUpdatesTitle) {
                    guard AppDelegate.updateEligibility.canUseInAppUpdates, let updater = AppDelegate.updater else {
                        NSSound.beep()
                        return
                    }
                    updater.checkForUpdates()
                }
                .disabled(!AppDelegate.updateEligibility.canUseInAppUpdates || AppDelegate.updater == nil)
            #endif

            Divider()

            Button("Quit SaneHosts") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .onAppear {
            WindowActionStorage.shared.openWindow = openWindow
            SettingsActionStorage.shared.capture(openSettings)
            #if SETAPP
                // SaneHosts is a menu bar app: opening its menu counts as use.
                SetappManager.shared.reportUsageEvent(.userInteraction)
            #endif
        }
    }
}

#if !SETAPP

    // MARK: - Sparkle Check for Updates

    struct CheckForUpdatesView: View {
        @ObservedObject private var checkForUpdatesViewModel: CheckForUpdatesViewModel

        init(updater: SPUUpdater?, updateEligibility: SaneUpdateEligibility) {
            checkForUpdatesViewModel = CheckForUpdatesViewModel(updater: updater, updateEligibility: updateEligibility)
        }

        var body: some View {
            Button(SaneStandardMenu.checkForUpdatesTitle) {
                checkForUpdatesViewModel.checkForUpdates()
            }
            .disabled(!checkForUpdatesViewModel.canCheckForUpdates)
            .help(checkForUpdatesViewModel.statusText)
        }
    }

    final class CheckForUpdatesViewModel: ObservableObject {
        @Published var canCheckForUpdates = false
        @Published var statusText: String = ""
        private let updater: SPUUpdater?
        private let updateEligibility: SaneUpdateEligibility

        init(updater: SPUUpdater?, updateEligibility: SaneUpdateEligibility) {
            self.updater = updater
            self.updateEligibility = updateEligibility
            statusText = updateEligibility.canUseInAppUpdates ? "" : updateEligibility.userFacingStatus
            guard updateEligibility.canUseInAppUpdates, let updater else { return }
            updater.publisher(for: \.canCheckForUpdates)
                .assign(to: &$canCheckForUpdates)
        }

        func checkForUpdates() {
            guard updateEligibility.canUseInAppUpdates, let updater else {
                NSSound.beep()
                return
            }
            updater.checkForUpdates()
        }
    }

    // MARK: - Sparkle Updater Delegate

    final class SaneHostsUpdaterDelegate: NSObject, SPUUpdaterDelegate {
        func feedURLString(for _: SPUUpdater) -> String? {
            "https://sanehosts.com/appcast.xml"
        }
    }

#endif
