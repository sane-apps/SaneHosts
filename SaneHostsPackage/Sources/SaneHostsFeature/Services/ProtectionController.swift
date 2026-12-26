import Foundation

/// The one path that turns protection on, off, or re-applies it. The main
/// window, the menu bar, the allowlist and list updates all go through here,
/// so the allowlist and the optional protection lock apply to every write.
@MainActor
public enum ProtectionController {
    /// - Returns: A warning when the hosts file was written but the DNS cache refresh failed.
    @discardableResult
    public static func activate(
        _ profile: Profile,
        interactive: Bool = true,
        requireUnlock: Bool = true,
        store: ProfileStore = .shared,
        hosts: HostsService = .shared,
        allowlist: AllowlistStore = .shared
    ) async throws -> String? {
        if requireUnlock, let reason = unlockReason(activating: profile, active: store.activeProfile) {
            try await unlock(reason)
        }
        return try await store.oneAtATime {
            let fullProfile = try await store.fullProfile(for: store.latest(profile))
            return try await write(fullProfile, interactive: interactive, store: store, hosts: hosts, allowlist: allowlist.allowlist)
        }
    }

    /// Writes exactly `fullProfile` and then saves it as the active profile.
    /// The caller holds the store's turn (`oneAtATime`).
    static func write(
        _ fullProfile: Profile,
        interactive: Bool,
        store: ProfileStore,
        hosts: HostsService,
        allowlist: HostAllowlist,
        requireOwnedSection: Bool = false
    ) async throws -> String? {
        let warning = try await hosts.activateProfile(
            fullProfile,
            allowlist: allowlist,
            interactive: interactive,
            requireOwnedSection: requireOwnedSection
        )
        try await markActiveAfterWrite(fullProfile, store: store)
        return warning
    }

    /// Does nothing when nothing is on and the hosts file holds no SaneHosts rules.
    @discardableResult
    public static func deactivate(
        requireUnlock: Bool = true,
        store: ProfileStore = .shared,
        hosts: HostsService = .shared,
        onlyOwnedRules: Bool = false
    ) async throws -> String? {
        if store.activeProfile == nil, try await !hosts.fileHasSaneHostsRules() {
            return nil
        }
        if requireUnlock {
            try await unlock("turn off protection")
        }
        return try await store.oneAtATime {
            let ids = Set(store.profiles.map(\.id))
            let activeName = store.activeProfile.map { HostsSanitizer.comment($0.name) }
            let warning = try await hosts.deactivateProfile { file in
                guard onlyOwnedRules else { return true }
                if let id = file.sectionProfileID { return ids.contains(id) }
                return file.hadOldHeader && activeName != nil && file.sectionProfileName == activeName
            }
            do {
                try await store.deactivate()
            } catch {
                try await store.deactivate()
            }
            return warning
        }
    }

    /// Writes the active profile again, for example after an edit or after the
    /// allowlist or its lists changed. Does nothing when protection is off.
    @discardableResult
    public static func reapplyActiveProfile(
        interactive: Bool = true,
        requireUnlock: Bool = true,
        store: ProfileStore = .shared,
        hosts: HostsService = .shared,
        allowlist: AllowlistStore = .shared
    ) async throws -> String? {
        guard let active = store.activeProfile else { return nil }
        if requireUnlock, let reason = unlockReason(activating: active, active: store.activeProfile) {
            try await unlock(reason)
        }
        return try await store.oneAtATime {
            // Protection may have been turned off while this waited its turn.
            guard let active = store.activeProfile else { return nil }
            let fullProfile = try await store.fullProfile(for: store.latest(active))
            return try await write(fullProfile, interactive: interactive, store: store, hosts: hosts, allowlist: allowlist.allowlist)
        }
    }

    /// Turning protection on from off only adds blocking, so it never asks.
    /// Switching away from the active profile can remove blocking, so it does.
    nonisolated static func unlockReason(activating profile: Profile, active: Profile?) -> String? {
        guard let active, active.id != profile.id else { return nil }
        return "switch protection to \(profile.name)"
    }

    /// Cancelling the Touch ID or password prompt is a quiet cancel, like
    /// cancelling any other macOS authentication.
    public static func unlock(_ reason: String) async throws {
        guard await ProtectionLock.authorize(reason) else {
            throw HostsServiceError.userCancelled
        }
    }

    /// The hosts file is already written at this point, so a failed local
    /// save is retried once to keep the UI in step with what is on disk.
    private static func markActiveAfterWrite(_ profile: Profile, store: ProfileStore) async throws {
        do {
            try await store.markAsActive(profile: profile)
        } catch {
            try await store.markAsActive(profile: profile)
        }
    }
}
