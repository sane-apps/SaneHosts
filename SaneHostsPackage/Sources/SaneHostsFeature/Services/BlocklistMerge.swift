import Foundation

/// Combines blocklists into one entry list. Two entries count as the same
/// when they point the same hostnames, in any order, at the same place.
public enum BlocklistMerge {
    public static let maxEntries = 500_000

    public static func key(for entry: HostEntry) -> String {
        entry.hostnames.map { $0.lowercased() }.sorted().joined(separator: ",")
    }

    /// `0.0.0.0` and `127.0.0.1` both block over IPv4, `::` and `::1` over IPv6,
    /// and lists use either. An IPv4 and an IPv6 line are never the same line.
    static func lineKey(for entry: HostEntry) -> String {
        let address = entry.ipAddress.lowercased()
        let target = if HostAllowlist.blockingAddresses.contains(address) {
            address.contains(":") ? "block6" : "block4"
        } else {
            address
        }
        return "\(target) \(key(for: entry))"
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
            if seen.insert(lineKey(for: entry)).inserted {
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
    ///
    /// Kept entries are deduplicated by address and hostnames, so the usual
    /// IPv4 + IPv6 pair (`0.0.0.0 host` and `:: host`) both survive. Each kept
    /// entry keeps its own on/off state; list entries the user turned off stay
    /// off.
    public static func refreshed(previous: [HostEntry], fresh: [HostEntry], limit: Int = maxEntries) -> [HostEntry] {
        let freshHostnames = Set(fresh.flatMap { $0.hostnames.map { $0.lowercased() } })
        var previousLines = Set<String>()
        var disabledLines = Set<String>()
        var disabledSites = Set<String>()
        var customEntries: [HostEntry] = []
        for entry in previous {
            let line = lineKey(for: entry)
            previousLines.insert(line)
            if !entry.isEnabled {
                disabledLines.insert(line)
                disabledSites.insert(key(for: entry))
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

        // Entries the user keeps are told apart by address as well as
        // hostnames, so a hand-added `0.0.0.0 host` and `:: host` both stay.
        // List entries are then dropped when a kept entry already names the
        // same hostnames, whatever its address.
        var merged: [HostEntry] = []
        merged.reserveCapacity(min(customEntries.count + fresh.count, limit))
        var seenExact = Set<String>()
        var customSites = Set<String>()
        for entry in customEntries {
            guard merged.count < limit else { return merged }
            let hostKey = key(for: entry)
            if seenExact.insert(exactKey(for: entry, hostKey: hostKey)).inserted {
                customSites.insert(hostKey)
                merged.append(entry)
            }
        }
        var seenLines = Set<String>()
        for var entry in fresh {
            guard merged.count < limit else { break }
            let site = key(for: entry)
            let line = lineKey(for: entry)
            guard !customSites.contains(site), seenLines.insert(line).inserted else { continue }
            // A site the user turned off stays off when the list adds its IPv6 line.
            if disabledLines.contains(line) || (disabledSites.contains(site) && !previousLines.contains(line)) {
                entry.isEnabled = false
            }
            merged.append(entry)
        }
        return merged
    }

    /// Lines in `fresh` that send a site to another address and were not in `previous`.
    static func newRedirects(previous: [HostEntry], fresh: [HostEntry]) -> [HostEntry] {
        let candidates = fresh.filter { !$0.isBlocking }
        guard !candidates.isEmpty else { return [] }
        let known = Set(previous.map(lineKey))
        return candidates.filter { !known.contains(lineKey(for: $0)) }
    }

    private static func exactKey(for entry: HostEntry, hostKey: String) -> String {
        "\(entry.ipAddress.lowercased()) \(hostKey)"
    }
}
