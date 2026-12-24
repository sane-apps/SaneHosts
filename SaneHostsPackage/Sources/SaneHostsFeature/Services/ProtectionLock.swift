import Foundation

/// Optional lock (Settings > General > Protection Lock). When it is on,
/// turning protection off, switching to another profile and changing Allowed Sites ask
/// for Touch ID or the Mac password first, and so do edits to the active
/// profile. List updates are not locked: they only refresh the lists the
/// person already chose. After one unlock, changes in the next two minutes
/// do not ask again, like sudo.
@MainActor
public enum ProtectionLock {
    public nonisolated static let enabledKey = "protectionLockEnabled"
    static let graceSeconds: TimeInterval = 120

    /// What one lock remembers and asks. The app has one; each test brings its own.
    @MainActor
    final class Session {
        var lastUnlock: Date?
        var defaults: UserDefaults = .standard
        var authenticate: (String) async -> Bool = { reason in
            await AuthenticationService().authenticate(reason: reason)
        }
        var now: () -> Date = Date.init
    }

    private static let live = Session()
    /// Set only inside a test's own task, so tests that run side by side never
    /// answer each other's prompts.
    @TaskLocal static var testSession: Session?
    static var session: Session {
        testSession ?? live
    }

    public static var isEnabled: Bool {
        session.defaults.bool(forKey: enabledKey)
    }

    /// True when the lock is off or the person authenticated. `reason` finishes
    /// the macOS sentence "SaneHosts is trying to ...".
    public static func authorize(_ reason: String) async -> Bool {
        guard isEnabled else { return true }
        let session = session
        if let lastUnlock = session.lastUnlock, session.now().timeIntervalSince(lastUnlock) < graceSeconds {
            return true
        }
        guard await session.authenticate(reason) else { return false }
        session.lastUnlock = session.now()
        return true
    }

    /// Turning the lock off always needs authentication, so the lock cannot be
    /// removed by whoever it is meant to stop.
    public static func setEnabled(_ enabled: Bool) async -> Bool {
        let session = session
        if !enabled, isEnabled {
            guard await session.authenticate("turn off the protection lock") else { return false }
        }
        session.lastUnlock = nil
        session.defaults.set(enabled, forKey: enabledKey)
        return true
    }
}
