import AppKit
import SaneUI
import SwiftUI
import UniformTypeIdentifiers

extension MainView {
    // MARK: - Preset Download

    func downloadPreset(_ preset: ProfilePreset) {
        guard !isDownloadingPreset else { return }
        guard licenseService.isPro else {
            proUpsellFeature = .downloadablePresets
            return
        }
        isDownloadingPreset = true

        Task {
            do {
                try await store.createProfile(from: preset)
                if let newProfile = store.profiles.first(where: { $0.name == preset.displayName }) {
                    selectedProfileIDs = [newProfile.id]
                    selectedPreset = nil
                }
            } catch {
                activationError = "Failed to download \(preset.displayName): \(error.localizedDescription)"
            }
            isDownloadingPreset = false
        }
    }

    /// Opens only the purchase window. It used to raise a "Warning" alert in the same update, which competed with it.
    func showPresetUpsell() {
        proUpsellFeature = .downloadablePresets
    }

    // MARK: - Context Menu

    @ViewBuilder
    func profileContextMenu(for profile: Profile) -> some View {
        if profile.isActive {
            Button {
                deactivateProfile()
            } label: {
                Label(ProtectionUXCopy.turnOffActionTitle, systemImage: SaneIcons.deactivate)
            }
        } else {
            Button {
                activateProfile(profile)
            } label: {
                Label("Activate", systemImage: SaneIcons.activate)
            }
        }

        Divider()

        Button {
            if licenseService.isPro {
                Task {
                    do {
                        selectedProfileIDs = try await [store.duplicate(profile: profile).id]
                    } catch {
                        activationError = HostsServiceError.actionErrorMessage(for: error, action: "Couldn’t duplicate \(profile.name)")
                    }
                }
            } else {
                proUpsellFeature = .duplicateProfile
            }
        } label: {
            Label(
                licenseService.isPro ? "Duplicate" : "Duplicate (Locked)",
                systemImage: licenseService.isPro ? SaneIcons.duplicate : "lock.fill"
            )
        }

        Button {
            exportProfile(profile)
        } label: {
            Label("Export...", systemImage: SaneIcons.export)
        }

        Divider()

        Button(role: .destructive) {
            if selectedProfileIDs.count > 1, selectedProfileIDs.contains(profile.id) {
                deleteWithConfirmation()
            } else {
                selectedProfileIDs = [profile.id]
                deleteWithConfirmation()
            }
        } label: {
            if selectedProfileIDs.count > 1, selectedProfileIDs.contains(profile.id) {
                Label("Delete \(selectedProfileIDs.count) Profiles", systemImage: SaneIcons.remove)
            } else {
                Label("Delete", systemImage: SaneIcons.remove)
            }
        }
        .disabled(profile.isActive)
    }

    // MARK: - Problems Found While Loading

    /// Says once, in plain words, what the launch could not do.
    func loadProblem() -> String? {
        if !store.unreadableProfiles.isEmpty {
            return "Could not read \(store.unreadableProfiles.joined(separator: ", ")). Check the file permissions and reopen SaneHosts."
        }
        if let error = store.error { return error.localizedDescription }
        if store.takeProtectionOffNotice() {
            return "Protection is off. The hosts file no longer contains your rules. Select a profile to enable protection again."
        }
        if let issue = store.hostsFileIssue {
            return "\(issue)\n\nYour profiles are here and can be edited. Protection can’t be changed until the file can be read."
        }
        if let orphanedRulesMessage { return orphanedRulesMessage }
        if !store.essentialsMissingLists.isEmpty {
            return "Essentials was made without \(store.essentialsMissingLists.formatted(.list(type: .and))), because the download failed. Open Essentials and choose Update Now to add what is missing."
        }
        return nil
    }

    var orphanedRulesMessage: String? {
        guard let name = store.orphanedRulesName else { return nil }
        return "Your hosts file still holds SaneHosts rules from “\(name)”, which may belong to another account. Removing these rules affects everyone on this Mac."
    }

    // MARK: - Single Profile Actions

    func activateProfile(_ profile: Profile) {
        guard !isActivating else { return }
        isActivating = true
        activationError = nil
        activationWarning = nil
        Task {
            defer { isActivating = false }
            do {
                if let warning = try await ProtectionController.activate(profile) {
                    activationWarning = warning
                } else {
                    withAnimation { showingActivationSuccess = true }
                }
            } catch {
                activationError = HostsServiceError.actionErrorMessage(
                    for: error,
                    action: "Couldn’t activate \(profile.name)"
                )
            }
        }
    }

    func deactivateProfile() {
        guard !isActivating else { return }
        isActivating = true
        activationError = nil
        activationWarning = nil
        Task {
            defer { isActivating = false }
            do {
                activationWarning = try await ProtectionController.deactivate()
            } catch {
                activationError = HostsServiceError.actionErrorMessage(
                    for: error,
                    action: "Couldn’t turn off protection"
                )
            }
        }
    }

    /// Saves the allowlist and, when protection is on, writes it to the hosts file.
    func saveAllowlist(_ allowlist: HostAllowlist) {
        Task {
            guard await ProtectionLock.authorize("change Allowed Sites") else { return }
            do {
                try AllowlistStore.shared.replace(with: allowlist)
            } catch {
                activationError = "Couldn’t save allowed sites: \(error.localizedDescription)"
                return
            }
            guard store.activeProfile != nil else { return }
            // Waits its turn when another change is still being written.
            do {
                activationWarning = try await ProtectionController.reapplyActiveProfile(requireUnlock: false)
            } catch {
                activationError = HostsServiceError.actionErrorMessage(
                    for: error,
                    action: "Allowed sites were saved, but couldn’t be applied"
                )
            }
        }
    }

    func exportProfile(_ profile: Profile) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(profile.name).hosts"

        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let fullProfile = try await store.fullProfile(for: profile)
                    let content = store.exportProfile(fullProfile)
                    try content.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    activationError = "Failed to export \(profile.name): \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Multi-Select Actions

    func deleteWithConfirmation() {
        // ⌘⌫ belongs to the text field while someone is typing in one.
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.deleteToBeginningOfLine(nil)
            return
        }
        guard !selectedProfileIDs.isEmpty else { return }
        let deletableCount = selectedProfiles.filter { !$0.isActive }.count
        if deletableCount == 0 {
            activationError = "Cannot delete active profiles. Turn off protection first."
            return
        }
        showingDeleteConfirmation = true
    }

    func deleteSelectedProfiles() {
        let idsToDelete = selectedProfiles.filter { !$0.isActive }.map(\.id)
        guard !idsToDelete.isEmpty else { return }

        let removed = store.deleteProfiles(ids: idsToDelete)
        selectedProfileIDs.subtract(removed)
        let remaining = Set(idsToDelete).subtracting(removed)
        if !remaining.isEmpty {
            activationError = remaining.count == 1
                ? "One profile couldn’t be moved to Backups. It’s still selected."
                : "\(remaining.count) profiles couldn’t be moved to Backups. They’re still selected."
        } else if selectedProfileIDs.isEmpty, let first = store.profiles.first {
            selectedProfileIDs = [first.id]
        }
    }

    func duplicateSelectedProfiles() {
        guard licenseService.isPro else {
            proUpsellFeature = .duplicateProfile
            return
        }
        let requested = selectedProfiles
        Task {
            var copies = Set<UUID>()
            var failed = Set<UUID>()
            for profile in requested {
                do {
                    let copy = try await store.duplicate(profile: profile)
                    copies.insert(copy.id)
                } catch {
                    failed.insert(profile.id)
                }
            }
            if !failed.isEmpty {
                selectedProfileIDs = failed
                activationError = "Copied \(copies.count) of \(requested.count) profiles. The ones that couldn’t be copied are still selected."
            } else if !copies.isEmpty {
                selectedProfileIDs = copies
            }
        }
    }

    func exportSelectedProfiles() {
        if selectedProfiles.count == 1, let profile = selectedProfiles.first {
            exportProfile(profile)
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose folder to export \(selectedProfiles.count) profiles"

        if panel.runModal() == .OK, let folderURL = panel.url {
            let profilesToExport = selectedProfiles
            Task {
                do {
                    for profile in profilesToExport {
                        let fullProfile = try await store.fullProfile(for: profile)
                        let content = Data(store.exportProfile(fullProfile).utf8)
                        let fileURL = ExportFile.unusedURL(in: folderURL, profileName: profile.name)
                        try content.write(to: fileURL, options: .withoutOverwriting)
                    }
                } catch {
                    activationError = "Failed to export profiles: \(error.localizedDescription)"
                }
            }
        }
    }

    func activateFirstSelected() {
        guard let profile = selectedProfiles.first else { return }
        activateProfile(profile)
    }
}

enum ExportFile {
    /// "Work.hosts", then "Work 2.hosts", so no file in the folder is replaced.
    static func unusedURL(in folder: URL, profileName: String) -> URL {
        var url = folder.appendingPathComponent("\(profileName).hosts")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(profileName) \(number).hosts")
            number += 1
        }
        return url
    }
}
