import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "HostsHelper")

public struct HostsPrivilegedWriteResult: Equatable, Sendable {
    public let didRefreshDNSCache: Bool

    public init(didRefreshDNSCache: Bool) {
        self.didRefreshDNSCache = didRefreshDNSCache
    }
}

@MainActor
public protocol HostsPrivilegedWriteFallback {
    func writeHostsFile(_ plan: HostsWritePlan) async throws -> HostsPrivilegedWriteResult
}

@MainActor
public enum HostsPrivilegedWriteFallbackRegistry {
    private static var currentFallback: (any HostsPrivilegedWriteFallback)?

    public static func install(_ fallback: (any HostsPrivilegedWriteFallback)?) {
        currentFallback = fallback
    }

    static func current() -> (any HostsPrivilegedWriteFallback)? {
        currentFallback
    }
}

// MARK: - XPC Protocol

/// Protocol defining the interface for the privileged helper tool.
/// The helper runs as a LaunchDaemon with root privileges and handles
/// operations that require elevated permissions.
@objc(HostsHelperProtocol)
public protocol HostsHelperProtocol {
    /// Writes content to /etc/hosts file
    /// - Parameters:
    ///   - content: The complete hosts file content to write
    ///   - reply: Callback with success status and optional error message
    func writeHostsFile(content: String, reply: @escaping (Bool, String?) -> Void)

    /// Flushes the DNS cache
    /// - Parameter reply: Callback with success status and optional error message
    func flushDNSCache(reply: @escaping (Bool, String?) -> Void)

    /// Gets the current /etc/hosts file content
    /// - Parameter reply: Callback with content or error message
    func readHostsFile(reply: @escaping (String?, String?) -> Void)

    /// Checks if the helper is running and responsive
    /// - Parameter reply: Callback with version string
    func getVersion(reply: @escaping (String) -> Void)
}

// MARK: - Helper Identity

/// Which privileged helper this app talks to. The direct and Setapp builds each
/// ship their own helper under their own launchd label and Mach service, because
/// launchd keeps one job per label: with a shared label, a Mac that already had the
/// released direct helper (which accepts only `com.mrsane.SaneHosts`) made the
/// Setapp app skip registering its own helper and then get refused.
public struct HostsHelperIdentity: Equatable, Sendable {
    /// launchd label, Mach service name and helper bundle ID (all the same).
    public let label: String

    public var machServiceName: String { label }
    public var helperBundleID: String { label }
    /// LaunchDaemon plist file name in `Contents/Library/LaunchDaemons`, which
    /// `SMAppService.daemon(plistName:)` looks up.
    public var daemonPlistName: String { "\(label).plist" }

    public static let directAppBundleID = "com.mrsane.SaneHosts"
    public static let setappAppBundleID = "com.mrsane.SaneHosts-setapp"

    /// The direct download's helper, unchanged since it shipped.
    public static let direct = HostsHelperIdentity(label: "com.mrsane.SaneHostsHelper")
    /// The Setapp build's helper (Setapp's `<app ID>-setapp.<name>` rule).
    public static let setapp = HostsHelperIdentity(label: "com.mrsane.SaneHosts-setapp.SaneHostsHelper")

    public static func forApp(bundleIdentifier: String?) -> HostsHelperIdentity {
        bundleIdentifier == setappAppBundleID ? .setapp : .direct
    }

    /// The helper that belongs to the running app.
    public static var current: HostsHelperIdentity {
        forApp(bundleIdentifier: Bundle.main.bundleIdentifier)
    }
}

// MARK: - Helper Constants

public enum HostsHelperConstants {
    public static var helperBundleID: String { HostsHelperIdentity.current.helperBundleID }

    public static var machServiceName: String { HostsHelperIdentity.current.machServiceName }

    public static let hostsFilePath = "/etc/hosts"

    public static let version = "1.0.2"

    /// From 1.0.2 the helper accepts any line that is already in the hosts file.
    static func keepsForeignLines(helperVersion: String) -> Bool {
        helperVersion.compare("1.0.2", options: .numeric) != .orderedAscending
    }

    /// LaunchDaemon plist filename (for SMAppService registration)
    public static var daemonPlistName: String { HostsHelperIdentity.current.daemonPlistName }
}

/// Once the privileged helper is running it already writes as root and
/// checks that the caller is the signed SaneHosts app. Extra
/// LocalAuthentication would ask for a password on every write on Macs
/// without Touch ID.
public enum HostsWriteAuthPolicy {
    public static func requiresLocalAuthentication(helperRunning: Bool) -> Bool {
        !helperRunning
    }
}

// MARK: - XPC Continuation Guard

/// Thread-safe one-shot flag to prevent double-resume of continuations.
///
/// XPC's `remoteObjectProxyWithErrorHandler` can fire the error handler
/// even after a reply handler has already been called (e.g. if the connection
/// invalidates right after a reply). Resuming a checked continuation twice
/// is undefined behavior (SIGILL). This guard ensures only the first caller wins.
private final class ContinuationGuard: @unchecked Sendable {
    private var _resumed = false
    private let lock = NSLock()

    /// Returns `true` exactly once. All subsequent calls return `false`.
    func claimResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_resumed else { return false }
        _resumed = true
        return true
    }
}

// MARK: - XPC Connection Manager

/// What HostsService asks of the privileged helper. Tests pass a fake.
protocol HostsHelperTalking: Sendable {
    func isHelperRunning() async -> Bool
    func runningHelperVersion() async -> String?
    func writeHostsFile(content: String) async throws
    func flushDNSCache() async throws
}

extension HostsHelperConnection: HostsHelperTalking {}

public final class HostsHelperConnection: @unchecked Sendable {
    private var connection: NSXPCConnection?
    private let lock = NSLock()

    public init() {}

    private func getOrCreateConnection() throws -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let existing = connection {
            return existing
        }

        let conn = NSXPCConnection(
            machServiceName: HostsHelperConstants.machServiceName,
            options: .privileged
        )
        conn.remoteObjectInterface = NSXPCInterface(with: HostsHelperProtocol.self)
        conn.invalidationHandler = { [weak self] in
            logger.info("XPC connection invalidated")
            guard let self else { return }
            lock.lock()
            connection = nil
            lock.unlock()
        }
        conn.interruptionHandler = { [weak self] in
            logger.warning("XPC connection interrupted")
            guard let self else { return }
            lock.lock()
            connection = nil
            lock.unlock()
        }
        conn.resume()
        connection = conn
        return conn
    }

    public func invalidate() {
        lock.lock()
        let conn = connection
        connection = nil
        lock.unlock()
        conn?.invalidate()
    }

    private static let xpcTimeout: TimeInterval = 5
    /// Up to 500,000 lines are checked and written before the helper answers.
    private static let writeTimeout: TimeInterval = 60

    public func writeHostsFile(content: String) async throws {
        let conn = try getOrCreateConnection()
        let (success, errorMessage): (Bool, String?) = try await withCheckedThrowingContinuation { continuation in
            let guard_ = ContinuationGuard()
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.writeTimeout) { [weak self] in
                guard guard_.claimResume() else { return }
                self?.invalidate()
                continuation.resume(throwing: HostsHelperError.connectionFailed)
            }
            let proxy = conn.remoteObjectProxyWithErrorHandler { _ in
                guard guard_.claimResume() else { return }
                continuation.resume(throwing: HostsHelperError.connectionFailed)
            }
            guard let helper = proxy as? HostsHelperProtocol else {
                guard guard_.claimResume() else { return }
                continuation.resume(throwing: HostsHelperError.connectionFailed)
                return
            }
            helper.writeHostsFile(content: content) { success, error in
                guard guard_.claimResume() else { return }
                continuation.resume(returning: (success, error))
            }
        }
        guard success else {
            throw HostsHelperError.writeFailed(errorMessage ?? "Unknown error")
        }
    }

    public func flushDNSCache() async throws {
        let conn = try getOrCreateConnection()
        let (success, errorMessage): (Bool, String?) = try await withCheckedThrowingContinuation { continuation in
            let guard_ = ContinuationGuard()
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.xpcTimeout) { [weak self] in
                guard guard_.claimResume() else { return }
                self?.invalidate()
                continuation.resume(throwing: HostsHelperError.connectionFailed)
            }
            let proxy = conn.remoteObjectProxyWithErrorHandler { _ in
                guard guard_.claimResume() else { return }
                continuation.resume(throwing: HostsHelperError.connectionFailed)
            }
            guard let helper = proxy as? HostsHelperProtocol else {
                guard guard_.claimResume() else { return }
                continuation.resume(throwing: HostsHelperError.connectionFailed)
                return
            }
            helper.flushDNSCache { success, error in
                guard guard_.claimResume() else { return }
                continuation.resume(returning: (success, error))
            }
        }
        guard success else {
            throw HostsHelperError.writeFailed(errorMessage ?? "DNS flush failed")
        }
    }

    public func isHelperRunning() async -> Bool {
        await runningHelperVersion() != nil
    }

    /// The version of the helper that is running, or nil when none answers.
    func runningHelperVersion() async -> String? {
        do {
            let conn = try getOrCreateConnection()
            return try await withCheckedThrowingContinuation { continuation in
                let guard_ = ContinuationGuard()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard guard_.claimResume() else { return }
                    self?.invalidate()
                    continuation.resume(throwing: HostsHelperError.connectionFailed)
                }
                let proxy = conn.remoteObjectProxyWithErrorHandler { error in
                    guard guard_.claimResume() else { return }
                    continuation.resume(throwing: error)
                }
                guard let helper = proxy as? HostsHelperProtocol else {
                    guard guard_.claimResume() else { return }
                    continuation.resume(throwing: HostsHelperError.connectionFailed)
                    return
                }
                helper.getVersion { version in
                    guard guard_.claimResume() else { return }
                    continuation.resume(returning: version)
                }
            }
        } catch {
            invalidate()
            return nil
        }
    }
}

// MARK: - Errors

public enum HostsHelperError: LocalizedError {
    case connectionFailed
    case helperNotInstalled
    case authenticationFailed
    case writeFailed(String)
    case readFailed(String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed:
            "Failed to connect to helper service"
        case .helperNotInstalled:
            "Helper tool is not installed"
        case .authenticationFailed:
            "Authentication failed"
        case let .writeFailed(msg):
            "Failed to write hosts file: \(msg)"
        case let .readFailed(msg):
            "Failed to read hosts file: \(msg)"
        }
    }
}
