import Foundation

/// Combines blocklists into one entry list. Two entries count as the same
/// when they name the same hostnames, in any order.
public enum BlocklistMerge {
    public static let maxEntries = 500_000

    public static func key(for entry: HostEntry) -> String {
        entry.hostnames.map { $0.lowercased() }.sorted().joined(separator: ",")
    }

    /// Compares what two entry lists would write, ignoring entry IDs and order.
    public static func signature(of entries: [HostEntry]) -> Set<String> {
        Set(entries.map { "\($0.isEnabled ? "+" : "-")\($0.ipAddress) \(key(for: $0))" })
    }

    /// Keeps the first copy of each entry, up to `limit` entries.
    public static func deduplicated(_ entries: [HostEntry], limit: Int = maxEntries) -> [HostEntry] {
        var seen = Set<String>()
        var unique: [HostEntry] = []
        unique.reserveCapacity(min(entries.count, limit))

        for entry in entries {
            guard unique.count < limit else { break }
            if seen.insert(key(for: entry)).inserted {
                unique.append(entry)
            }
        }
        return unique
    }

    /// Builds the new entry list for a profile whose lists were downloaded
    /// again. Entries the user turned off stay off, and every entry the user
    /// added by hand is kept even when no list contains it, whether it blocks
    /// a host or redirects it somewhere else.
    ///
    /// Entries saved before `HostEntry.isUserAdded` existed carry no flag, so
    /// one rule recovers it: a blocking entry with no line number whose
    /// hostnames are all absent from the fresh lists is treated as hand-added
    /// and marked. That keeps a leftover from an older import (a list header or
    /// a commented example) on such a profile, which is the cheaper mistake:
    /// losing a block the user typed is worse than carrying one stale line.
    /// Leftovers the fresh lists still name are deduplicated as before.
    public static func refreshed(previous: [HostEntry], fresh: [HostEntry], limit: Int = maxEntries) -> [HostEntry] {
        let freshHostnames = Set(fresh.flatMap { $0.hostnames.map { $0.lowercased() } })
        var disabledKeys = Set<String>()
        var customEntries: [HostEntry] = []
        for entry in previous {
            if !entry.isEnabled {
                disabledKeys.insert(key(for: entry))
            }
            guard !entry.isSystemEntry else { continue }
            if entry.isUserAdded {
                customEntries.append(entry)
                continue
            }
            guard entry.lineNumber == nil else { continue }

            if !HostAllowlist.blockingAddresses.contains(entry.ipAddress) {
                customEntries.append(entry)
            } else if !entry.hostnames.allSatisfy({ freshHostnames.contains($0.lowercased()) }) {
                var recovered = entry
                recovered.isUserAdded = true
                customEntries.append(recovered)
            }
        }

        var merged = deduplicated(customEntries + fresh, limit: limit)
        if !disabledKeys.isEmpty {
            for index in merged.indices where disabledKeys.contains(key(for: merged[index])) {
                merged[index].isEnabled = false
            }
        }
        return merged
    }
}
