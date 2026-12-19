import Darwin
import Foundation

/// The part of the helper that checks and swaps the hosts file, apart from XPC
/// so it can be tested on ordinary files. The package tests compile this same
/// file through a link in their folder.
struct HostsFileReplacer {
    static let maxBytes = 25 * 1024 * 1024

    var hostsPath = "/etc/hosts"
    /// Nil in tests, which cannot hand files to root.
    var owner: (user: String, group: String)? = ("root", "wheel")

    var backupPath: String {
        hostsPath + ".sanehosts.backup"
    }

    enum Refusal: LocalizedError {
        case invalidContent(String)
        case backupFailed(String)

        var errorDescription: String? {
            switch self {
            case let .invalidContent(reason):
                "Refusing to write invalid hosts content: \(reason)"
            case let .backupFailed(reason):
                "Nothing was written, because the first copy of the hosts file could not be made: \(reason)"
            }
        }
    }

    func replace(with content: String) throws {
        try validate(content)
        try makeFirstBackup()
        try content.write(toFile: hostsPath, atomically: true, encoding: .utf8)

        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o644]
        if let owner {
            attributes[.ownerAccountName] = owner.user
            attributes[.groupOwnerAccountName] = owner.group
        }
        try FileManager.default.setAttributes(attributes, ofItemAtPath: hostsPath)
    }

    /// Keeps the file as it was before SaneHosts first wrote it. Copied under
    /// another name first, so a half-made copy is never taken for the real one.
    private func makeFirstBackup() throws {
        let files = FileManager.default
        var directory: ObjCBool = false
        if files.fileExists(atPath: backupPath, isDirectory: &directory) {
            guard !directory.boolValue else { throw Refusal.backupFailed("Backup path is a directory") }
            return
        }
        guard files.fileExists(atPath: hostsPath) else { return }
        let part = backupPath + ".part"
        if files.fileExists(atPath: part, isDirectory: &directory), directory.boolValue {
            throw Refusal.backupFailed("Staging path is a directory")
        }
        do {
            if files.fileExists(atPath: part) { try files.removeItem(atPath: part) }
            try files.copyItem(atPath: hostsPath, toPath: part)
            try files.moveItem(atPath: part, toPath: backupPath)
        } catch {
            try? files.removeItem(atPath: part)
            throw Refusal.backupFailed(error.localizedDescription)
        }
    }

    // MARK: - Checking

    /// New lines must be a valid address and valid names. A line that is in the
    /// hosts file already was written by someone else and may stay as it is.
    func validate(_ content: String) throws {
        guard content.utf8.count <= Self.maxBytes else {
            throw Refusal.invalidContent("hosts content is too large")
        }
        guard !content.contains("\0") else {
            throw Refusal.invalidContent("hosts content contains NUL bytes")
        }

        var linesAlreadyThere: Set<String>?
        for line in Self.lines(of: content) {
            guard let problem = Self.problem(in: line) else { continue }
            let known = linesAlreadyThere ?? currentLines()
            linesAlreadyThere = known
            guard known.contains(line) else {
                throw Refusal.invalidContent(problem)
            }
        }
    }

    private func currentLines() -> Set<String> {
        guard let data = FileManager.default.contents(atPath: hostsPath) else { return [] }
        return Set(Self.lines(of: Self.decode(data)))
    }

    private static func problem(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

        let parts = trimmed.prefix { $0 != "#" }.split { $0.isWhitespace }.map(String.init)
        guard parts.count >= 2, isValidIPAddress(parts[0]) else { return "invalid hosts line" }
        return parts.dropFirst().allSatisfy(isValidHostname) ? nil : "invalid hostname"
    }

    private static func lines(of text: String) -> [String] {
        text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    /// Same reading as `HostsFileText.decode` in the app, so lines compare equal.
    private static func decode(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        return data.split(separator: 0x0A, omittingEmptySubsequences: false).map { bytes in
            let line = Data(bytes)
            return String(data: line, encoding: .utf8)
                ?? String(data: line, encoding: .windowsCP1252)
                ?? String(data: line, encoding: .isoLatin1)
                ?? String(decoding: line, as: UTF8.self)
        }.joined(separator: "\n")
    }

    private static func isValidIPAddress(_ string: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, string, &v4) == 1 || inet_pton(AF_INET6, string, &v6) == 1
    }

    private static func isValidHostname(_ string: String) -> Bool {
        guard !string.isEmpty, string.count <= 253 else { return false }
        let labels = string.split(separator: ".")
        guard !labels.isEmpty else { return false }
        return labels.allSatisfy { label in
            guard label.count <= 63,
                  let first = label.first,
                  first.isLetter || first.isNumber else { return false }
            return label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }
}
