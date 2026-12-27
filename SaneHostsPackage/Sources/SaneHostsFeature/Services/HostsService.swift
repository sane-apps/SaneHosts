import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "HostsService")

/// Reads and writes /etc/hosts. Every write starts from the file as it is at
/// that moment and changes only SaneHosts' own section (`HostsFileText`).
/// Writes go through the privileged helper daemon; if it can't be reached,
/// the app falls back to an administrator prompt owned by the app target.
@MainActor
@Observable
public final class HostsService {
    public static let shared: HostsService = {
        guard let root = ProfileStore.fixtureStorageRoot() else { return HostsService() }
        _ = ProfileStore.fixtureHostsURL(in: root)
        return HostsService(fixtureRoot: root)
    }()

    public private(set) var isWriting = false
    public private(set) var lastError: HostsServiceError?

    /// Tracks whether the last successful write used the XPC helper.
    /// Used to route DNS flush through the helper (root) when available.
    private var lastWriteUsedHelper = false

    /// Non-nil when the direct-build fallback already attempted DNS refresh
    /// inside the same administrator-authorized operation as the hosts write.
    private var lastFallbackDNSRefreshSucceeded: Bool?

    private let hostsURL: URL
    private let copies: HostsFileCopies
    /// Set only for test and screenshot runs, which use their own file.
    private let directWrite: (@MainActor (String) async throws -> Void)?
    private let helperConnection: any HostsHelperTalking
    /// Set only by tests, in place of the macOS password prompt.
    private let testPasswordRoute: (any HostsPrivilegedWriteFallback)?

    nonisolated static let maxHostsFileBytes = 25 * 1024 * 1024

    public init() {
        hostsURL = URL(fileURLWithPath: HostsHelperConstants.hostsFilePath)
        copies = HostsFileCopies(
            directory: AllowlistStore.storageDirectory().appendingPathComponent(HostsFileCopies.folderName, isDirectory: true)
        )
        directWrite = nil
        helperConnection = HostsHelperConnection()
        testPasswordRoute = nil
    }

    init(hostsURL: URL, copiesURL: URL, directWrite: @escaping @MainActor (String) async throws -> Void) {
        self.hostsURL = hostsURL
        copies = HostsFileCopies(directory: copiesURL)
        self.directWrite = directWrite
        helperConnection = HostsHelperConnection()
        testPasswordRoute = nil
    }

    /// Tests check the helper and password routes with fakes and a private file.
    init(
        hostsURL: URL,
        copiesURL: URL,
        helper: any HostsHelperTalking,
        passwordRoute: any HostsPrivilegedWriteFallback
    ) {
        self.hostsURL = hostsURL
        copies = HostsFileCopies(directory: copiesURL)
        directWrite = nil
        helperConnection = helper
        testPasswordRoute = passwordRoute
    }

    /// Screenshot and test runs work on their own file, never the Mac's. A
    /// missing or linked file is refused; there is no helper or password route.
    convenience init(fixtureRoot: URL) {
        let hosts = fixtureRoot.appendingPathComponent(ProfileStore.fixtureHostsName)
        self.init(hostsURL: hosts, copiesURL: fixtureRoot.appendingPathComponent(HostsFileCopies.folderName)) { content in
            try ProfileStore.validateFixtureHosts(hosts)
            try Data(content.utf8).write(to: hosts, options: .atomic)
        }
    }

    // MARK: - Reading

    /// The file's bytes, or nil when there is no hosts file. Anything else that
    /// stops the read throws, so nothing is ever written over a file we could not see.
    nonisolated static func readLiveFile(at url: URL) throws -> Data? {
        if url.lastPathComponent == ProfileStore.fixtureHostsName {
            try ProfileStore.validateFixtureHosts(url)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw HostsServiceError.readFailed(error.localizedDescription)
        }
        guard data.count <= maxHostsFileBytes else {
            throw HostsServiceError.readFailed("it is larger than 25 MB")
        }
        return data
    }

    private func liveText() async throws -> HostsFileText {
        let url = hostsURL
        return try await Task.detached(priority: .userInitiated) {
            try HostsFileText(Self.readLiveFile(at: url))
        }.value
    }

    /// True when the hosts file holds anything SaneHosts wrote.
    public func fileHasSaneHostsRules() async throws -> Bool {
        try await liveText().hasSaneHostsRules
    }

    /// True when the hosts file already says exactly what this profile would write.
    func isApplied(_ profile: Profile, allowlist: HostAllowlist) async throws -> Bool {
        let url = hostsURL
        return try await Task.detached(priority: .userInitiated) {
            let live = try Self.readLiveFile(at: url)
            return live == Data(HostsFileText(live).text(applying: profile, allowlist: allowlist).utf8)
        }.value
    }

    /// True when the helper daemon is running, so a write needs no password prompt.
    public func canWriteWithoutPrompt() async -> Bool {
        if directWrite != nil {
            return true
        }
        #if DEBUG
            if AuthenticationService.debugBypassEnabled {
                return true
            }
        #endif
        return await helperConnection.isHelperRunning()
    }

    // MARK: - Writing

    /// Reads the file, lets `change` work on it, keeps a dated copy and writes
    /// the result. Writes nothing when nothing would change.
    ///
    /// With `interactive` false the write never falls back to a password
    /// prompt; it fails with `helperUnavailable` instead.
    /// - Returns: False when the file already said the right thing.
    private func rewrite(
        interactive: Bool,
        _ change: @escaping @Sendable (HostsFileText) throws -> String?
    ) async throws -> Bool {
        guard !isWriting else {
            logger.warning("Write already in progress, skipping concurrent write")
            throw HostsServiceError.writeInProgress
        }

        isWriting = true
        lastError = nil
        lastWriteUsedHelper = false
        lastFallbackDNSRefreshSucceeded = nil

        defer { isWriting = false }

        let url = hostsURL
        let copies = copies
        do {
            let plan: HostsWritePlan? = try await Task.detached(priority: .userInitiated) {
                let live = try Self.readLiveFile(at: url)
                let file = HostsFileText(live)
                guard let content = try change(file), Data(content.utf8) != live else { return nil }
                let plan = HostsWritePlan(content: content, replacing: live)
                do {
                    try HostsContentValidator.validate(content, keeping: plan.linesAlreadyThere)
                } catch {
                    throw HostsServiceError.refused(error.localizedDescription)
                }
                if let live {
                    do {
                        try copies.keep(live)
                    } catch {
                        throw HostsServiceError.copyFailed(error.localizedDescription)
                    }
                }
                return plan
            }.value
            guard let plan else { return false }

            try await write(plan, interactive: interactive)
            copies.recordWritten(Data(plan.content.utf8))
            return true
        } catch {
            lastError = error as? HostsServiceError
            throw error
        }
    }

    private func write(_ plan: HostsWritePlan, interactive: Bool) async throws {
        if let directWrite {
            try await directWrite(plan.content)
            return
        }

        #if DEBUG
            // Debug bypass - skip auth entirely in debug builds if enabled
            if AuthenticationService.debugBypassEnabled {
                logger.debug("Bypassing authentication, simulating write")
                logger.debug("Would write \(plan.content.utf8.count) bytes to /etc/hosts")
                return
            }
        #endif

        do {
            try await writeViaHelper(plan)
            lastWriteUsedHelper = true
        } catch let error as HostsServiceError {
            // Auth-related errors (userCancelled, authenticationFailed) —
            // user already saw a dialog, do NOT fall back to AppleScript
            throw error
        } catch {
            // Only fall through to the app-owned fallback if the helper was
            // unreachable BEFORE any auth dialog was shown (connectionFailed).
            if case HostsHelperError.connectionFailed = error {
                guard interactive,
                      let fallbackWriter = testPasswordRoute ?? HostsPrivilegedWriteFallbackRegistry.current()
                else {
                    throw HostsServiceError.helperUnavailable
                }
                logger.info("XPC helper unavailable, using direct-build privileged fallback")
                let result = try await fallbackWriter.writeHostsFile(plan)
                lastFallbackDNSRefreshSucceeded = result.didRefreshDNSCache
            } else {
                // Post-auth helper failure (writeFailed, etc.) —
                // user already authenticated, do NOT show another dialog
                throw HostsServiceError.writePermissionDenied(error.localizedDescription)
            }
        }
    }

    // MARK: - XPC Helper Path

    /// Write using the privileged helper daemon.
    ///
    /// The helper already runs as root and checks the caller is signed
    /// SaneHosts. LocalAuthentication is not repeated on this path.
    private func writeViaHelper(_ plan: HostsWritePlan) async throws {
        guard let version = await helperConnection.runningHelperVersion() else {
            throw HostsHelperError.connectionFailed
        }
        // A helper left running from before an update refuses lines other
        // programs wrote in a shape it does not know. The password route takes them.
        if !HostsHelperConstants.keepsForeignLines(helperVersion: version),
           (try? HostsContentValidator.validate(plan.content)) == nil {
            logger.info("The running helper predates this app and would refuse kept lines")
            throw HostsHelperError.connectionFailed
        }

        do {
            guard try Self.readLiveFile(at: hostsURL) == plan.replacing else {
                throw HostsServiceError.changedMeanwhile
            }
            try await helperConnection.writeHostsFile(content: plan.content)
        } catch HostsHelperError.connectionFailed where (try? Data(contentsOf: hostsURL)) == Data(plan.content.utf8) {
            logger.info("The helper's answer was lost, but the file is written")
        }
        logger.info("Hosts file written via XPC helper")
    }

    // MARK: - Profile Operations

    /// Writes this profile's section and leaves every other line alone.
    /// - Returns: A warning when the hosts file was written but the DNS cache refresh failed.
    @discardableResult
    public func activateProfile(
        _ profile: Profile,
        allowlist: HostAllowlist = HostAllowlist(),
        interactive: Bool = true,
        requireOwnedSection: Bool = false
    ) async throws -> String? {
        let didWrite = try await rewrite(interactive: interactive) { file in
            if requireOwnedSection {
                let owns = file.sectionProfileID.map { $0 == profile.id }
                    ?? (file.hadOldHeader && file.sectionProfileName == HostsSanitizer.comment(profile.name))
                guard owns else { throw ForeignProtection() }
            }
            return file.text(applying: profile, allowlist: allowlist)
        }
        return didWrite ? await dnsWarning(after: "Profile activated") : nil
    }

    /// Removes SaneHosts' section and leaves every other line alone.
    /// Does nothing when the file holds no SaneHosts rules.
    /// - Returns: A warning when the hosts file was written but the DNS cache refresh failed.
    @discardableResult
    public func deactivateProfile() async throws -> String? {
        try await deactivateProfile { _ in true }
    }

    func deactivateProfile(owns: @escaping @Sendable (HostsFileText) -> Bool) async throws -> String? {
        let didWrite = try await rewrite(interactive: true) { file in
            guard file.hasSaneHostsRules else { return nil }
            guard owns(file) else { throw ForeignProtection() }
            return file.textWithoutSection()
        }
        return didWrite ? await dnsWarning(after: "Profile deactivated") : nil
    }

    /// If the flush fails, the hosts file was still updated: warn instead of throwing.
    private func dnsWarning(after action: String) async -> String? {
        guard directWrite == nil else { return nil }
        do {
            try await flushDNSCache()
            return nil
        } catch {
            let warning = "\(action), but DNS cache refresh did not complete: \(error.localizedDescription). Restart your browser or restart your Mac if changes are not visible yet."
            logger.warning("\(warning)")
            return warning
        }
    }

    // MARK: - DNS Flush Routing

    /// Flush DNS cache using the appropriate method based on how the write was performed.
    /// - XPC path: Uses helperConnection.flushDNSCache() (runs as root, can signal mDNSResponder)
    /// - Fallback path: Reuses the DNS outcome from the same privileged operation
    ///   that wrote the hosts file, avoiding an impossible unprivileged HUP.
    /// - Debug path: Uses DNSService.shared.flushCache().
    private func flushDNSCache() async throws {
        if directWrite != nil { return }
        if lastWriteUsedHelper {
            logger.info("Flushing DNS via XPC helper (root)")
            try await helperConnection.flushDNSCache()
        } else if let succeeded = lastFallbackDNSRefreshSucceeded {
            guard succeeded else {
                throw DNSServiceError.flushFailed("privileged DNS cache refresh did not complete")
            }
            logger.info("DNS was refreshed by the privileged fallback operation")
        } else {
            logger.info("Flushing DNS via DNSService")
            try await DNSService.shared.flushCache()
        }
    }
}

/// One prepared write: the finished text and the exact file it replaces.
public struct HostsWritePlan: Sendable {
    public let content: String
    /// Nil when there was no hosts file.
    public let replacing: Data?

    /// Lines other programs wrote stay even when SaneHosts would not write them itself.
    public var linesAlreadyThere: Set<String> {
        guard let replacing else { return [] }
        return Set(HostsFileText.lines(of: HostsFileText.decode(replacing)))
    }
}

// MARK: - Errors

public enum HostsServiceError: LocalizedError {
    case tempFileWriteFailed(String)
    case writePermissionDenied(String)
    case readFailed(String)
    case invalidContent
    case helperUnavailable
    case authenticationFailed(String)
    case userCancelled
    case writeInProgress
    case copyFailed(String)
    case refused(String)
    case changedMeanwhile

    /// Returns no customer-facing message when the user dismisses macOS
    /// authentication. All real failures remain visible with action context.
    public static func actionErrorMessage(for error: Error, action: String) -> String? {
        if let serviceError = error as? HostsServiceError {
            switch serviceError {
            case .userCancelled:
                return nil
            default:
                break
            }
        }

        return "\(action): \(error.localizedDescription)"
    }

    /// For sheets that stay open: a closed prompt also needs a word there,
    /// because the typed text was not saved.
    static func saveErrorMessage(for error: Error) -> String {
        actionErrorMessage(for: error, action: "Not saved")
            ?? "Not saved, because the password prompt was closed."
    }

    public var errorDescription: String? {
        switch self {
        case let .tempFileWriteFailed(reason):
            return "Failed to prepare hosts file: \(reason)"
        case let .writePermissionDenied(reason):
            return "Permission denied: \(reason)"
        case let .readFailed(reason):
            return "SaneHosts can’t read your hosts file, so it changed nothing: \(reason)"
        case .invalidContent:
            return "Invalid hosts file content"
        case .helperUnavailable:
            return "SaneHosts couldn't reach its helper service. Reopen the app and try again."
        case let .authenticationFailed(reason):
            return "Authentication failed: \(reason)"
        case .userCancelled:
            return "Operation cancelled"
        case .writeInProgress:
            return "A write operation is already in progress. Please wait and try again."
        case let .copyFailed(reason):
            return "SaneHosts couldn’t keep a copy of your hosts file, so it changed nothing: \(reason)"
        case let .refused(reason):
            return "SaneHosts changed nothing: \(reason)"
        case .changedMeanwhile:
            return "Another program changed the hosts file at the same moment. Nothing was written. Please try again."
        }
    }
}

struct ForeignProtection: Error {}
