import AppKit
import SaneUI
import SwiftUI
import UniformTypeIdentifiers

extension RemoteImportSheet {
    // MARK: - Footer

    var footer: some View {
        VStack(spacing: 14) {
            if !selectedSources.isEmpty || !customURL.isEmpty {
                HStack {
                    Text("Profile Name:")
                        .font(.body)
                        .foregroundColor(.white)
                    TextField(suggestedName, text: $profileName)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .padding(10)
                        .background(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white)
                        .cornerRadius(8)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.24), lineWidth: 1))
                }
            }

            if let error {
                SheetErrorRow(message: error)
            }

            HStack {
                if selectedSources.isEmpty, customURL.isEmpty {
                    Text("Select blocklists to import")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                } else if !customURL.isEmpty {
                    Text(customURLStatus)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                } else if selectedSources.count == 1 {
                    Text("1 blocklist selected")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                } else if selectedSources.count > 1 {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.merge")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.indigo)
                        Text("\(selectedSources.count) blocklists will be merged")
                            .font(.system(size: 13, weight: .semibold))
                            .fontWeight(.medium)
                            .foregroundColor(.white)
                    }
                }

                Spacer()

                Button("Cancel") {
                    cancelImport()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(SaneActionButtonStyle())

                Button(importButtonTitle) {
                    startImport()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(SaneActionButtonStyle(prominent: true))
                .disabled(!canImport)
            }
        }
    }

    /// The importer refuses http:// lists, so the sheet must not offer to import one.
    nonisolated static func isInsecureURL(_ url: String) -> Bool {
        url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
    }

    nonisolated static func customImportURL(_ input: String, chosenFile: URL?) -> URL? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let chosenFile, chosenFile.isFileURL, chosenFile.absoluteString == value { return chosenFile }
        guard !value.contains(where: \.isWhitespace), let url = URL(string: value),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    var canImport: Bool {
        guard !isImporting else { return false }
        if customURL.isEmpty { return !selectedSources.isEmpty }
        return Self.customImportURL(customURL, chosenFile: chosenFileURL) != nil
    }

    var customURLStatus: String {
        if error != nil { return "Not imported" }
        if chosenFileURL != nil { return "Importing this file only" }
        return Self.customImportURL(customURL, chosenFile: chosenFileURL) != nil
            ? "Importing this URL only" : "Enter an HTTPS URL or choose a file"
    }

    var importButtonTitle: String {
        if customURL.isEmpty, selectedSources.count > 1 {
            "Import & Merge"
        } else {
            "Import"
        }
    }

    var suggestedName: String {
        if let chosenFileURL {
            return chosenFileURL.deletingPathExtension().lastPathComponent
        } else if !customURL.isEmpty {
            return URL(string: customURL)?.host ?? "Custom"
        } else if selectedSources.count == 1 {
            let sourceId = selectedSources.first ?? ""
            return BlocklistCatalog.all.first { $0.id == sourceId }?.name ?? "Blocklist"
        } else if selectedSources.count > 1 {
            let sources = BlocklistCatalog.all.filter { selectedSources.contains($0.id) }
            return generateCombinedName(from: sources)
        }
        return "Blocklist"
    }

    func generateCombinedName(from sources: [BlocklistSource]) -> String {
        guard !sources.isEmpty else { return "Combined Blocklist" }

        if sources.count <= 3 {
            let names = sources.map { shortenSourceName($0.name) }
            return names.joined(separator: " + ")
        }

        let firstName = shortenSourceName(sources[0].name)
        return "\(firstName) + \(sources.count - 1) more"
    }

    func shortenSourceName(_ name: String) -> String {
        var shortened = name
        let removables = ["Steven Black ", " Unified", " Basic", " Default", " Block", " List", " Filter"]
        for removable in removables {
            shortened = shortened.replacingOccurrences(of: removable, with: "")
        }
        return shortened.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Import Progress Overlay

    var importProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                ProgressView(value: importProgress)
                    .progressViewStyle(.linear)
                    .frame(width: 200)
                    .tint(.blue)

                Text(currentImportName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)

                if customURL.isEmpty, selectedSources.count > 1 {
                    Text("Importing \(Int(importProgress * Double(selectedSources.count))) of \(selectedSources.count)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                }

                Button("Cancel") {
                    cancelImport()
                }
                .buttonStyle(SaneActionButtonStyle())
                .accessibilityLabel("Cancel import")
                .disabled(isSaving)
            }
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(.ultraThinMaterial)
            )
        }
    }

    // MARK: - Import Logic

    func startImport() {
        guard canImport, let session = importSession else { return }
        let finalName = profileName.isEmpty ? suggestedName : profileName
        let custom = Self.customImportURL(customURL, chosenFile: chosenFileURL)
        let selected = selectedSources
        let sync = RemoteSyncService(session: session)
        isImporting = true
        importProgress = 0
        error = nil

        importTask = Task { @MainActor in
            defer {
                isSaving = false
                isImporting = false
                importTask = nil
            }

            do {
                if let url = custom {
                    currentImportName = url.isFileURL ? "Reading \(url.lastPathComponent)…" : "Downloading \(url.host ?? "custom")…"
                    let remoteFile = try await sync.fetch(from: url)
                    try Task.checkCancellation()
                    isSaving = true
                    currentImportName = "Saving profile…"
                    let profile = try await store.createRemote(name: finalName, url: url, entries: remoteFile.entries)
                    onCreated(profile)
                    dismiss()
                    return
                }

                let sources = BlocklistCatalog.all.filter { selected.contains($0.id) }
                guard !sources.isEmpty else { throw RemoteSyncError.invalidURL }
                var allEntries: [HostEntry] = []
                var seenHostnames: Set<String> = []
                let maxImportedEntries = BlocklistMerge.maxEntries

                for (index, source) in sources.enumerated() {
                    try Task.checkCancellation()
                    guard allEntries.count < maxImportedEntries else { break }
                    currentImportName = "Downloading \(source.name)…"
                    importProgress = Double(index) / Double(sources.count)

                    let remoteFile = try await sync.fetch(from: source.url)

                    for (entryIndex, entry) in remoteFile.entries.enumerated() {
                        if entryIndex.isMultiple(of: 4096) {
                            await Task.yield()
                            try Task.checkCancellation()
                        }
                        guard allEntries.count < maxImportedEntries else { break }
                        if seenHostnames.insert(BlocklistMerge.key(for: entry)).inserted {
                            allEntries.append(entry)
                        }
                    }
                }

                try Task.checkCancellation()
                isSaving = true
                importProgress = 1.0
                currentImportName = "Saving profile…"

                let profile: Profile = if sources.count == 1 {
                    try await store.createRemote(
                        name: finalName,
                        url: sources[0].url,
                        entries: allEntries
                    )
                } else {
                    try await store.createMerged(
                        name: finalName,
                        entries: allEntries,
                        sourceCount: sources.count,
                        sourceURLs: sources.map(\.url)
                    )
                }

                onCreated(profile)
                dismiss()

            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancelImport() {
        // Once persistence starts, report the actual outcome of the write.
        guard !isSaving, let importTask else { return }
        importTask.cancel()
        currentImportName = "Canceling…"
    }
}
