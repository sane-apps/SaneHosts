import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "BlocklistUpdater")

public enum BlocklistUpdateError: LocalizedError {
    case noSources
    case sourceFailed(name: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .noSources:
            "This profile has no lists to update."
        case let .sourceFailed(name, reason):
            "Couldn’t download \(name): \(reason). Your current lists are unchanged."
        }
    }
}

public struct BlocklistUpdateResult: Sendable, Equatable {
    public let previousCount: Int
    public let newCount: Int
    public let didChange: Bool
    /// Set when the hosts file was rewritten but the DNS cache refresh failed.
    public let warning: String?
    /// New lines that would send a site to another address and were left out.
    public let redirectsLeftOut: Int
}

/// Downloads a profile's lists again and swaps in the new entries.
@MainActor
public enum BlocklistUpdater {
    /// The lists a profile can be refreshed from. Presets are found by name
    /// for profiles made before source URLs were saved.
    public static func sourceURLs(for profile: Profile) -> [URL] {
        if case let .remote(url, _) = profile.source {
            return [url]
        }
        if let urls = profile.sourceURLs, !urls.isEmpty {
            return urls
        }
        if let preset = ProfilePreset.matching(profile) {
            return preset.blocklistSources.map(\.url)
        }
        return []
    }

    public static func canUpdate(_ profile: Profile) -> Bool {
        !sourceURLs(for: profile).isEmpty
    }

    public static func lastUpdated(_ profile: Profile) -> Date? {
        if let listsUpdatedAt = profile.listsUpdatedAt {
            return listsUpdatedAt
        }
        if case let .remote(_, lastFetched) = profile.source {
            return lastFetched
        }
        return nil
    }

    /// Any failed list stops the update, so a network hiccup never leaves a
    /// profile with only part of its protection. For the active profile the
    /// hosts file is written first and the profile saved only after that
    /// succeeds, so the two never drift apart.
    ///
    /// A customer's own list may send sites to another address. New lines that
    /// do are added only after `approveRedirects` says yes; without it, as in
    /// the weekly update, they are left out.
    public static func update(
        _ profile: Profile,
        interactive: Bool = true,
        store: ProfileStore = .shared,
        hosts: HostsService = .shared,
        allowlist: AllowlistStore = .shared,
        fetcher: RemoteSyncService = RemoteSyncService(),
        approveRedirects: (@MainActor ([HostEntry]) async -> Bool)? = nil
    ) async throws -> BlocklistUpdateResult {
        let urls = sourceURLs(for: profile)
        guard !urls.isEmpty else { throw BlocklistUpdateError.noSources }

        var downloaded: [HostEntry] = []
        for url in urls {
            do {
                let file = try await fetcher.fetch(from: url)
                downloaded.append(contentsOf: file.entries)
            } catch {
                throw BlocklistUpdateError.sourceFailed(name: displayName(for: url), reason: error.localizedDescription)
            }
        }

        let redirects = try await BlocklistMerge.newRedirects(
            previous: latestFullProfile(profile, in: store).entries,
            fresh: downloaded
        )
        var leftOut = Set<String>()
        if !redirects.isEmpty, await approveRedirects?(redirects) != true {
            leftOut = Set(redirects.map(BlocklistMerge.lineKey))
            downloaded.removeAll { !$0.isBlocking && leftOut.contains(BlocklistMerge.lineKey(for: $0)) }
        }
        let fresh = downloaded
        let declinedNames = Set(redirects.filter { leftOut.contains(BlocklistMerge.lineKey(for: $0)) }.flatMap { $0.hostnames.map { $0.lowercased() } })

        return try await store.oneAtATime {
            // Read the profile again by id: the user may have toggled, added or
            // removed entries while the lists downloaded, and `profile` is the
            // copy taken before that (#2258).
            let current = try await latestFullProfile(profile, in: store)
            let retained = current.entries.filter { entry in
                entry.hostnames.contains { declinedNames.contains($0.lowercased()) }
            }
            let refreshedEntries = BlocklistMerge.refreshed(previous: current.entries, fresh: retained + fresh)
            let didChange = BlocklistMerge.signature(of: refreshedEntries) != BlocklistMerge.signature(of: current.entries)

            var updated = current
            if didChange {
                updated.entries = refreshedEntries
                try store.backUp(current)
            }
            updated.listsUpdatedAt = Date()
            if case let .remote(url, _) = current.source {
                updated.source = .remote(url: url, lastFetched: Date())
            } else if current.sourceURLs == nil {
                updated.sourceURLs = urls
            }

            var warning: String?
            // An earlier edit may still be waiting to be applied, so compare
            // with the hosts file itself, not only with the old lists.
            var mustWrite = false
            if store.activeProfile?.id == current.id {
                if !interactive, try await !hosts.fileHasSaneHostsRules() {
                    // Protection may have been turned off while the download was running.
                    try await store.recordMissingProtection()
                    updated.isActive = false
                } else {
                    mustWrite = didChange
                    if !mustWrite {
                        mustWrite = try await !hosts.isApplied(updated, allowlist: allowlist.allowlist)
                    }
                }
            }
            if mustWrite {
                warning = try await ProtectionController.write(
                    updated,
                    interactive: interactive,
                    store: store,
                    hosts: hosts,
                    allowlist: allowlist.allowlist,
                    requireOwnedSection: !interactive
                )
            } else {
                try await store.save(profile: updated)
            }

            logger.info("Updated lists for \(profile.name, privacy: .public): \(current.entries.count) -> \(updated.entries.count)")
            return BlocklistUpdateResult(
                previousCount: current.entries.count,
                newCount: updated.entries.count,
                didChange: didChange,
                warning: warning,
                redirectsLeftOut: leftOut.count
            )
        }
    }

    private static func latestFullProfile(_ profile: Profile, in store: ProfileStore) async throws -> Profile {
        guard let latest = store.profiles.first(where: { $0.id == profile.id }) else {
            throw ProfileStoreError.profileNotFound
        }
        return try await store.fullProfile(for: latest)
    }

    static func displayName(for url: URL) -> String {
        if let source = BlocklistCatalog.all.first(where: { $0.url == url }) {
            return source.name
        }
        return url.isFileURL ? url.lastPathComponent : (url.host ?? url.absoluteString)
    }
}
