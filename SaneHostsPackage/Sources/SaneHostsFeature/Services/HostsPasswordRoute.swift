import Foundation

/// The shell command behind the password prompt, used until the helper is
/// approved. The new file is finished next to the old one and then swapped in,
/// so a full disk or a power cut leaves the old file whole.
public enum HostsPasswordRoute {
    /// Another program changed the hosts file while the password prompt was open.
    public static let changedMeanwhileCode = 75
    public static let backupFailedCode = 73

    public static func command(
        newFile: String,
        expectedFile: String?,
        hostsPath: String = "/etc/hosts",
        owner: String = "root:wheel"
    ) -> String {
        let hosts = quoted(hostsPath)
        let staged = quoted(hostsPath + ".sanehosts.new")
        let backup = quoted(hostsPath + ".sanehosts.backup")
        let backupPart = quoted(hostsPath + ".sanehosts.backup.part")

        let unchanged = if let expectedFile {
            "/usr/bin/cmp -s \(quoted(expectedFile)) \(hosts) || exit \(changedMeanwhileCode)"
        } else {
            "[ ! -e \(hosts) ] || exit \(changedMeanwhileCode)"
        }
        return [
            "/bin/rm -f \(staged) || exit 74",
            "/bin/rm -f \(backupPart) || exit \(backupFailedCode)",
            "[ ! -d \(backup) ] || exit \(backupFailedCode)",
            unchanged,
            "if [ -e \(hosts) ] && [ ! -e \(backup) ]; then "
                + "{ /bin/cp -p \(hosts) \(backupPart) && /bin/mv -f \(backupPart) \(backup); } "
                + "|| { /bin/rm -f \(backupPart); exit \(backupFailedCode); }; fi",
            "{ /bin/cp \(quoted(newFile)) \(staged) && /usr/sbin/chown \(owner) \(staged) && /bin/chmod 644 \(staged) "
                + "&& /usr/bin/cmp -s \(quoted(newFile)) \(staged) && { \(unchanged); } && /bin/mv -f \(staged) \(hosts); } "
                + "|| { /bin/rm -f \(staged); exit 74; }"
        ].joined(separator: "; ")
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
