import CryptoKit
import Foundation

/// Dated copies of the hosts file, kept in the customer's Library. A copy is
/// made before a write whenever the file is not exactly what SaneHosts last
/// wrote, so every version another program or person made is kept. The first
/// copy is never removed.
struct HostsFileCopies: Sendable {
    static let folderName = "Hosts File Copies"

    let directory: URL
    var limit = 20

    private var lastWrittenURL: URL {
        directory.appendingPathComponent(".last-written")
    }

    /// Throws when the copy cannot be made; the caller must not write then.
    func keep(_ data: Data, now: Date = Date()) throws {
        let digest = Self.digest(of: data)
        if (try? String(contentsOf: lastWrittenURL, encoding: .utf8)) == digest {
            return
        }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let existing = try all()
        if let newest = existing.last, try Data(contentsOf: newest) == data {
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let name = "hosts-\(formatter.string(from: now))"
        // Retention may leave gaps. Never reuse a lower sequence number.
        let last = existing.map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0.hasPrefix(name + "-") }
            .compactMap { Int($0.dropFirst(name.count + 1)) }.max() ?? 0
        guard last < Int.max else { throw CocoaError(.fileWriteFileExists) }
        let url = directory.appendingPathComponent("\(name)-\(last + 1).txt")
        // Publish only a complete copy and never replace an existing path.
        let pending = directory.appendingPathComponent(".pending-\(UUID().uuidString)")
        try data.write(to: pending, options: .atomic)
        do {
            try FileManager.default.moveItem(at: pending, to: url)
        } catch {
            try? FileManager.default.removeItem(at: pending)
            throw error
        }

        let copies = try all()
        for old in copies.dropFirst().dropLast(limit - 1) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    func recordWritten(_ data: Data) {
        try? Self.digest(of: data).write(to: lastWrittenURL, atomically: true, encoding: .utf8)
    }

    /// Oldest first; the names sort by date.
    func all() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { url in
                let pattern = #"^hosts-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}-[1-9][0-9]*\.txt\z"#
                guard url.lastPathComponent.range(of: pattern, options: .regularExpression) != nil else { return false }
                let resource = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return resource.isRegularFile == true && resource.isSymbolicLink == false
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
