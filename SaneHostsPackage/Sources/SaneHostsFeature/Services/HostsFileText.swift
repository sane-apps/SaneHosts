import Foundation

/// A hosts file split in two: the section SaneHosts wrote, and everything else.
/// Everything else belongs to the customer, macOS or other programs (Docker,
/// VPN apps) and is written back word for word.
public struct HostsFileText: Sendable {
    static let sectionStart = "# ---- Profile: "
    static let sectionEnd = "# ---- End Profile ----"
    static let sectionNote = "# SaneHosts rewrites only the lines in this section."
    static let sectionID = "# SaneHosts profile ID: "
    /// Standard macOS lines, used only when the file has no localhost line at all.
    static let standardLines = ["127.0.0.1\tlocalhost", "255.255.255.255\tbroadcasthost", "::1\tlocalhost"]

    /// Lines SaneHosts did not write, in their original order.
    public private(set) var outsideLines: [String] = []
    public private(set) var hasSection = false
    public private(set) var sectionProfileName: String?
    public private(set) var sectionProfileID: UUID?
    /// SaneHosts 1.1.30 and older replaced the whole file and signed its header.
    private(set) var hadOldHeader = false
    private var sectionPosition: Int?

    public var hasSaneHostsRules: Bool {
        hasSection || hadOldHeader
    }

    public init(_ data: Data?) {
        self.init(text: data.map(Self.decode) ?? "")
    }

    init(text: String) {
        let lines = Self.lines(of: text)
        var legacySectionPending = false
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if Self.trimmed(line) == "# Managed by SaneHosts" {
                hadOldHeader = true
                legacySectionPending = true
                index = Self.endOfOldHeader(in: lines, from: index)
            } else if line.hasPrefix(Self.sectionStart),
                      legacySectionPending || Self.hasOwnershipMarker(in: lines, from: index) {
                legacySectionPending = false
                index = readSection(in: lines, from: index)
            } else {
                outsideLines.append(line)
                index += 1
            }
        }
    }

    // MARK: - Reading

    /// Hosts files are UTF-8, but an old comment can hold a single byte in
    /// another encoding. Only that line is read the old way.
    static func decode(_ data: Data) -> String {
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

    /// Splits on line feeds only, so Windows line endings survive untouched.
    static func lines(of text: String) -> [String] {
        text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    private static func trimmed(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func endOfOldHeader(in lines: [String], from start: Int) -> Int {
        var index = start + 1
        for prefix in ["# Profile: ", "# Last modified: "] where index < lines.count && lines[index].hasPrefix(prefix) {
            index += 1
        }
        if index < lines.count, trimmed(lines[index]) == "##" {
            index += 1
        }
        return index
    }

    // Old writers emitted a single section after their header. New ones
    // identify each section locally. A generic profile label belongs to the user.
    private static func hasOwnershipMarker(in lines: [String], from start: Int) -> Bool {
        for line in lines.dropFirst(start + 1) {
            if line.hasPrefix(sectionStart) || line.hasPrefix(sectionEnd) { return false }
            if line.hasPrefix(sectionNote), trimmed(line) == sectionNote { return true }
            if line.hasPrefix(sectionID), UUID(uuidString: trimmed(String(line.dropFirst(sectionID.count)))) != nil {
                return true
            }
        }
        return false
    }

    private mutating func readSection(in lines: [String], from start: Int) -> Int {
        hasSection = true
        sectionPosition = sectionPosition ?? outsideLines.count
        if sectionProfileName == nil {
            var name = Self.trimmed(String(lines[start].dropFirst(Self.sectionStart.count)))
            if name.hasSuffix(" ----") {
                name.removeLast(5)
            }
            sectionProfileName = name
        }

        var end = start + 1
        while end < lines.count, !lines[end].hasPrefix(Self.sectionEnd), !lines[end].hasPrefix(Self.sectionStart) {
            end += 1
        }
        let isComplete = end < lines.count && lines[end].hasPrefix(Self.sectionEnd)

        var index = start + 1
        while index < end {
            let line = lines[index]
            if line.hasPrefix(Self.sectionID) {
                sectionProfileID = sectionProfileID ?? UUID(uuidString: Self.trimmed(String(line.dropFirst(Self.sectionID.count))))
            } else if line != Self.sectionNote, !Self.isSectionEntry(line) {
                if isComplete {
                    // Someone typed this between our lines. It is not ours.
                    if !Self.trimmed(line).isEmpty {
                        outsideLines.append(line)
                    }
                } else if index == lines.count - 1, Self.isCutOffAddress(line) {
                    // The last line of a file whose write was cut short.
                } else {
                    // No end marker: our lines stop at the first one we cannot have written.
                    return index
                }
            }
            index += 1
        }
        guard isComplete else { return end }

        // Older versions left no line break after the end marker, so
        // `echo "…" >> /etc/hosts` landed on the same line.
        let joined = Self.trimmed(String(lines[end].dropFirst(Self.sectionEnd.count)))
        if !joined.isEmpty {
            let isUsable = (try? HostsContentValidator.validate(joined)) != nil
            outsideLines.append(isUsable ? joined : "# \(joined)")
        }
        return end + 1
    }

    /// The exact shape of `HostEntry.hostsFileLine`: address, one tab, names.
    private static func isSectionEntry(_ line: String) -> Bool {
        let body = line.hasPrefix("# ") ? line.dropFirst(2) : line[...]
        guard let tab = body.firstIndex(of: "\t") else { return false }
        let names = body[body.index(after: tab)...]
        guard let first = names.first, !first.isWhitespace, !names.contains("\t") else { return false }
        return HostsParser().isValidIPAddress(String(body[..<tab]))
    }

    private static func isCutOffAddress(_ line: String) -> Bool {
        line.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" || $0 == "#" || $0 == " " || $0 == "\t" }
    }

    // MARK: - Writing

    /// The whole file with this profile's section in it.
    public func text(applying profile: Profile, allowlist: HostAllowlist = HostAllowlist()) -> String {
        assemble(section: sectionLines(for: profile, allowlist: allowlist))
    }

    /// The whole file without any SaneHosts lines.
    public func textWithoutSection() -> String {
        assemble(section: [])
    }

    private func assemble(section: [String]) -> String {
        var lines = outsideLines
        // Files end in a line break, which reads back as one empty last line.
        if lines.last != "" {
            lines.append("")
        }
        var position = min(sectionPosition ?? lines.count - 1, lines.count - 1)
        if !hasLocalhostLine {
            lines.insert(contentsOf: Self.standardLines, at: 0)
            position += Self.standardLines.count
        }
        lines.insert(contentsOf: section, at: position)
        return lines.joined(separator: "\n")
    }

    private var hasLocalhostLine: Bool {
        outsideLines.contains { line in
            let words = Self.activeWords(of: line)
            return (words.first == "127.0.0.1" || words.first == "::1") && words.dropFirst().contains("localhost")
        }
    }

    private func sectionLines(for profile: Profile, allowlist: HostAllowlist) -> [String] {
        var alreadyThere = Set<String>()
        for line in outsideLines {
            let words = Self.activeWords(of: line)
            for name in words.dropFirst() {
                alreadyThere.insert("\(words[0]) \(name)")
            }
        }

        var lines = [
            "\(Self.sectionStart)\(HostsSanitizer.comment(profile.name)) ----",
            Self.sectionNote,
            "\(Self.sectionID)\(profile.id.uuidString)"
        ]
        for entry in allowlist.apply(to: profile.entries) where !entry.isSystemEntry {
            if entry.isEnabled, !alreadyThere.isEmpty {
                let address = entry.ipAddress.lowercased()
                if entry.hostnames.allSatisfy({ alreadyThere.contains("\(address) \($0.lowercased())") }) {
                    continue
                }
            }
            lines.append(entry.hostsFileLine)
        }
        lines.append(Self.sectionEnd)
        return lines
    }

    private static func activeWords(of line: String) -> [String] {
        line.prefix { $0 != "#" }.split { $0.isWhitespace }.map { $0.lowercased() }
    }
}
