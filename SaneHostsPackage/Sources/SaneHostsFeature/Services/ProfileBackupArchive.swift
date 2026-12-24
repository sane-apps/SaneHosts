import Darwin
import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "ProfileStore")

/// Owns profile backup snapshots, corrupted-profile recovery from backup, and
/// the private (0600/0700) permissions on everything under the storage root.
struct ProfileBackupArchive: Sendable {
    let profilesDirectoryURL: URL
    let backupsDirectoryURL: URL
    let maxBackupsPerProfile: Int

    private var fileManager: FileManager {
        .default
    }

    /// Deletion is one same-volume move, never a best-effort copy followed
    /// by an unconditional removal. Never overwrite a previous recovery file.
    func archiveForDeletion(_ profile: Profile) throws -> URL {
        struct Identity: Decodable {
            let id: UUID
            let isActive: Bool
        }

        let source = profilesDirectoryURL.appendingPathComponent("\(profile.id.uuidString).json", isDirectory: false)
        try validateRoot(profilesDirectoryURL.deletingLastPathComponent())
        let folder = try folderAttributes(profilesDirectoryURL)
        let archive = try folderAttributes(backupsDirectoryURL)
        guard maxBackupsPerProfile > 0, folder.st_dev == archive.st_dev else {
            throw ProfileStoreError.saveFailed("The backup folder is unavailable.")
        }
        // Also guard against a stale row from before the file was replaced
        // or another window activated this profile.
        let before = try stamp(source)
        let identity = try JSONDecoder().decode(Identity.self, from: Data(contentsOf: source, options: .mappedIfSafe))
        guard identity.id == profile.id else {
            throw ProfileStoreError.invalidProfileIdentity("Profile changed before deletion")
        }
        guard !identity.isActive else { throw ProfileStoreError.cannotDeleteActive }
        let target = newSnapshotURL(for: profile.id)
        guard try stamp(source) == before else {
            throw ProfileStoreError.saveFailed("Profile changed before deletion.")
        }
        try protectPrivateFile(source)
        try fileManager.moveItem(at: source, to: target)
        return target
    }

    /// Keeps a copy of the saved profile before a change that removes entries.
    /// - Returns: False when no copy could be made.
    @discardableResult
    func backup(_ profile: Profile) -> Bool {
        let source = profilesDirectoryURL.appendingPathComponent("\(profile.id.uuidString).json", isDirectory: false)
        let target = newSnapshotURL(for: profile.id)
        do {
            try validateDirectories()
            let before = try stamp(source)
            try fileManager.copyItem(at: source, to: target)
            do {
                try protectPrivateFile(target)
                guard try stamp(source) == before else {
                    throw ProfileStoreError.saveFailed("Profile changed while it was being copied.")
                }
            } catch {
                try? fileManager.removeItem(at: target)
                throw error
            }
            trimHistory(keeping: [profile.id: target])
            return true
        } catch {
            logger.error("Profile backup failed: \(error.localizedDescription)")
            return false
        }
    }

    private func newSnapshotURL(for id: UUID) -> URL {
        let micros = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        return backupsDirectoryURL.appendingPathComponent("\(id.uuidString)_\(micros)_\(UUID().uuidString).json", isDirectory: false)
    }

    /// A moved file retains its original creation date. Sort by the archive
    /// timestamp instead. Continue to read the original ISO-8601 file names.
    private struct Snapshot {
        let url: URL
        let id: UUID
        let date: Date
    }

    private func snapshots(for ids: Set<UUID>) throws -> [Snapshot] {
        try validateRoot(backupsDirectoryURL.deletingLastPathComponent())
        _ = try folderAttributes(backupsDirectoryURL)
        let files = try fileManager.contentsOfDirectory(at: backupsDirectoryURL, includingPropertiesForKeys: nil)
        return files.compactMap { url in
            guard url.pathExtension == "json" else { return nil }
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_", omittingEmptySubsequences: false)
            guard let prefix = parts.first, let id = UUID(uuidString: String(prefix)), ids.contains(id) else { return nil }
            let date: Date
            if parts.count == 3, parts[1].count == 16, let micros = UInt64(parts[1]),
               UUID(uuidString: String(parts[2])) != nil {
                date = Date(timeIntervalSince1970: Double(micros) / 1_000_000)
            } else if parts.count == 2, parts[1].count == 20 {
                let stamp = String(parts[1])
                let value = stamp.prefix(11) + stamp.suffix(9).replacingOccurrences(of: "-", with: ":")
                guard let parsed = ISO8601DateFormatter().date(from: String(value)) else { return nil }
                date = parsed
            } else {
                return nil
            }
            guard (try? privateFileAttributes(url)) != nil else { return nil }
            return Snapshot(url: url, id: id, date: date)
        }.sorted { $0.date > $1.date }
    }

    /// One directory scan for the whole batch. Always retain this operation's
    /// copy even after a system clock change. An excess backup is safe to keep.
    func trimHistory(keeping latest: [UUID: URL]) {
        guard !latest.isEmpty, maxBackupsPerProfile > 0 else { return }
        do {
            let stored = try snapshots(for: Set(latest.keys))
            var kept: [UUID: Int] = [:]
            // Foundation can return a directory-relative URL for the same
            // file. All entries here are immediate children of the same folder.
            for file in stored where file.url.lastPathComponent != latest[file.id]?.lastPathComponent {
                kept[file.id, default: 0] += 1
                guard kept[file.id, default: 0] >= maxBackupsPerProfile else { continue }
                _ = try privateFileAttributes(file.url)
                try fileManager.removeItem(at: file.url)
            }
        } catch {
            logger.warning("Could not trim backup history. Existing copies were retained.")
        }
    }

    /// Ask only for identity, type and permissions. lstat never follows a
    /// link in the last component, including during the initial library scan.
    private func metadata(_ url: URL) throws -> stat {
        var info = stat()
        let ok = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return lstat(path, &info) == 0
        }
        guard ok else { throw ProfileStoreError.saveFailed("Check that the profile is still available and try again.") }
        return info
    }

    private func folderAttributes(_ url: URL) throws -> stat {
        let info = try metadata(url)
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw ProfileStoreError.saveFailed("Expected a private storage directory.")
        }
        return info
    }

    private func privateFileAttributes(_ url: URL) throws -> stat {
        let info = try metadata(url)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw ProfileStoreError.saveFailed("Expected a private profile file.")
        }
        return info
    }

    struct FileStamp: Equatable, Sendable {
        let volume: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        fileprivate init(_ info: stat) {
            volume = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    func stamp(_ file: URL) throws -> FileStamp {
        try FileStamp(privateFileAttributes(file))
    }

    /// Keep the directory open from write to rename. The staging file is
    /// private even before it receives data, and readers only see whole files.
    func write(_ bytes: Data, id: UUID, replacing original: FileStamp?) throws {
        // Check the directories on each write, including a warm store.
        // Only a first load or explicit reload walks existing files.
        try protectStoragePermissions(repairExistingFiles: false)
        let folder = open(profilesDirectoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw ProfileStoreError.saveFailed("Cannot open the profiles folder.") }
        defer { close(folder) }
        let name = id.uuidString + ".json"
        let temp = ".new-" + UUID().uuidString
        let fd = openat(folder, temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ProfileStoreError.saveFailed("Cannot create a private profile file.") }

        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: bytes)
            try handle.close()
            if let original {
                var current = stat()
                guard fstatat(folder, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                      current.st_mode & S_IFMT == S_IFREG, current.st_nlink == 1,
                      original == FileStamp(current) else {
                    throw ProfileStoreError.saveFailed("This profile changed while saving. Reload and try again.")
                }
            }
            let flags = original == nil ? UInt32(RENAME_EXCL) : 0
            guard renameatx_np(folder, temp, folder, name, flags) == 0 else {
                throw ProfileStoreError.saveFailed("Could not save the profile. Existing files were kept.")
            }
        } catch {
            unlinkat(folder, temp, 0)
            throw error
        }
    }

    /// Preserve the exact damaged bytes before putting a recovered file in place.
    func quarantine(_ file: URL, original: FileStamp) throws -> URL {
        try validateDirectories()
        guard try stamp(file) == original else {
            throw ProfileStoreError.loadFailed("A profile changed during recovery. Reload and try again.")
        }
        try protectPrivateFile(file)
        var target = backupsDirectoryURL.appendingPathComponent("CORRUPTED_\(file.lastPathComponent)")
        if fileManager.fileExists(atPath: target.path) {
            target = backupsDirectoryURL.appendingPathComponent("CORRUPTED_\(UUID().uuidString)_\(file.lastPathComponent)")
        }
        try fileManager.moveItem(at: file, to: target)
        return target
    }

    /// Attempt to recover a corrupted profile from backup
    func recover(id: UUID) -> Profile? {
        do {
            let backups = try snapshots(for: [id]).map(\.url)
            for backup in backups {
                do {
                    let data = try Data(contentsOf: backup)
                    let profile = try JSONDecoder().decode(Profile.self, from: data)
                    guard profile.id == id, !profile.name.isEmpty else {
                        logger.debug(" Ignoring backup with mismatched profile identity: \(backup.lastPathComponent)")
                        continue
                    }
                    logger.debug(" Recovered profile from backup: \(backup.lastPathComponent)")
                    return profile
                } catch {
                    continue // Try next backup
                }
            }
        } catch {
            logger.debug(" Recovery scan failed: \(error.localizedDescription)")
        }
        return nil
    }

    func validateRoot(_ root: URL) throws {
        _ = try folderAttributes(root)
    }

    func validateDirectories() throws {
        try validateRoot(profilesDirectoryURL.deletingLastPathComponent())
        _ = try folderAttributes(profilesDirectoryURL)
        _ = try folderAttributes(backupsDirectoryURL)
    }

    func protectStoragePermissions(repairExistingFiles: Bool = true) throws {
        try validateRoot(profilesDirectoryURL.deletingLastPathComponent())
        for folder in [profilesDirectoryURL, backupsDirectoryURL] {
            let info = try folderAttributes(folder)
            if info.st_mode & 0o7777 != 0o700 {
                try setPrivatePermissions(0o700, for: folder)
            }
        }

        // On initial use and each reload repair older libraries. Subsequent
        // creates only need to protect the new file and its parent folders.
        guard repairExistingFiles else { return }
        for directory in [profilesDirectoryURL, backupsDirectoryURL] {
            let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" {
                let info = try metadata(file)
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { continue }
                if info.st_mode & 0o7777 != 0o600 { try setPrivatePermissions(0o600, for: file) }
            }
        }
    }

    func protectPrivateFile(_ url: URL) throws {
        let info = try privateFileAttributes(url)
        if info.st_mode & 0o7777 != 0o600 { try setPrivatePermissions(0o600, for: url) }
    }

    private func setPrivatePermissions(_ permissions: mode_t, for url: URL) throws {
        let ok = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return fchmodat(AT_FDCWD, path, permissions, AT_SYMLINK_NOFOLLOW) == 0
        }
        guard ok else { throw ProfileStoreError.saveFailed("Could not make profile storage private.") }
    }
}
