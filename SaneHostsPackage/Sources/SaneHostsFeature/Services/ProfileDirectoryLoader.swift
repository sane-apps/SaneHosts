import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mrsane.SaneHosts", category: "ProfileStore")

struct LoadResult: Sendable {
    var unreadable: [String]
    var validProfiles: [Profile]
    var corruptedFiles: [(URL, ProfileBackupArchive.FileStamp)]
}

/// Scans the profiles directory, decoding small profiles fully and large ones
/// as identity-checked summaries, then recovers corrupted files from backup or
/// quarantines them.
@MainActor
struct ProfileDirectoryLoader {
    let profilesDirectoryURL: URL
    let backupsDirectoryURL: URL
    let largeProfilePreviewEntryLimit: Int
    let largeProfileSummaryThresholdBytes: Int64
    let archive: ProfileBackupArchive

    private var fileManager: FileManager {
        .default
    }

    /// Returns the loaded profiles, unsorted. Corrupted files are recovered
    /// from backup and re-persisted via `saveRecovered`, or quarantined.
    func load(saveRecovered: @MainActor (Profile) async throws -> Void) async throws -> (profiles: [Profile], unreadable: [String]) {
        let profilesDir = profilesDirectoryURL
        let previewLimit = largeProfilePreviewEntryLimit
        let summaryThresholdBytes = largeProfileSummaryThresholdBytes
        let storage = archive
        try storage.validateDirectories()

        // Phase 1: Read and decode valid profiles in background
        let result = try await Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            let files = try fileManager.contentsOfDirectory(at: profilesDir, includingPropertiesForKeys: nil)
            let jsonFiles = files.filter { $0.pathExtension == "json" }

            var unreadable: [String] = []
            var validProfiles: [Profile] = []
            var corruptedFiles: [(URL, ProfileBackupArchive.FileStamp)] = []

            for file in jsonFiles {
                // Ignore links, directories and other files that are not ours.
                guard let version = try? storage.stamp(file) else { continue }
                do {
                    guard let canonicalID = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                        throw ProfileStoreError.invalidProfileIdentity("Profile filename is not a UUID")
                    }

                    let profile: Profile
                    if version.size > summaryThresholdBytes {
                        profile = try LargeProfileSummaryLoader.loadSummary(
                            from: file,
                            previewEntryLimit: previewLimit
                        )
                    } else {
                        let data = try Data(contentsOf: file)

                        guard !data.isEmpty else {
                            logger.debug(" Empty file detected: \(file.lastPathComponent)")
                            corruptedFiles.append((file, version))
                            continue
                        }

                        profile = try JSONDecoder().decode(Profile.self, from: data)
                        guard profile.id == canonicalID else {
                            throw ProfileStoreError.invalidProfileIdentity("Stored profile ID does not match its filename")
                        }
                    }

                    guard !profile.name.isEmpty else {
                        logger.debug(" Invalid profile (empty name): \(file.lastPathComponent)")
                        corruptedFiles.append((file, version))
                        continue
                    }

                    validProfiles.append(profile)
                } catch let error as CocoaError where error.code != .fileReadCorruptFile {
                    // A transient read error is not evidence of corrupt data.
                    unreadable.append(file.lastPathComponent)
                } catch {
                    logger.debug(" Failed to load \(file.lastPathComponent): \(error.localizedDescription)")
                    corruptedFiles.append((file, version))
                }
            }
            return LoadResult(unreadable: unreadable, validProfiles: validProfiles, corruptedFiles: corruptedFiles)
        }.value

        var loadedProfiles = result.validProfiles
        let corruptedFiles = result.corruptedFiles

        // Phase 2: Handle corrupted files (Main Actor)
        for (file, version) in corruptedFiles {
            let filename = file.deletingPathExtension().lastPathComponent
            let recovered = UUID(uuidString: filename).flatMap { archive.recover(id: $0) }
            let quarantine = try archive.quarantine(file, original: version)
            guard let recovered else { continue }
            do {
                try await saveRecovered(recovered)
                loadedProfiles.append(recovered)
            } catch {
                // Restoring the source lets a later launch retry. A newly
                // arrived file always wins and the quarantine remains intact.
                if !fileManager.fileExists(atPath: file.path) {
                    try? fileManager.moveItem(at: quarantine, to: file)
                }
                throw error
            }
        }

        return (loadedProfiles, result.unreadable.sorted())
    }
}
