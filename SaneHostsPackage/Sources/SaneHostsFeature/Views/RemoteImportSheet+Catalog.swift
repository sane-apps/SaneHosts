import AppKit
import SaneUI
import SwiftUI
import UniformTypeIdentifiers

extension RemoteImportSheet {
    // MARK: - URL Liveness Checking

    func checkAllURLs() {
        guard !isCheckingURLs, !isImporting else { return }

        isCheckingURLs = true

        for source in BlocklistCatalog.all {
            urlStatus[source.id] = .checking
        }

        urlCheckTask?.cancel()
        urlCheckTask = Task {
            let sources = BlocklistCatalog.all
            let concurrencyLimit = 6
            var nextIndex = 0

            await withTaskGroup(of: (String, URLCheckStatus).self) { group in
                func enqueueNext() {
                    guard nextIndex < sources.count else { return }
                    let source = sources[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (source.id, .unavailable(0)) }
                        let status = await checkURL(source.url)
                        return (source.id, status)
                    }
                }

                for _ in 0 ..< min(concurrencyLimit, sources.count) {
                    enqueueNext()
                }

                for await (id, status) in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    await MainActor.run {
                        urlStatus[id] = status
                    }
                    enqueueNext()
                }
            }

            await MainActor.run {
                isCheckingURLs = false
                urlCheckTask = nil
            }
        }
    }

    func checkURL(_ url: URL) async -> URLCheckStatus {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10

        do {
            guard let session = importSession else { return .unavailable(0) }
            let (_, response) = try await session.data(for: request)
            if let httpResponse = response as? HTTPURLResponse {
                if (200 ... 299).contains(httpResponse.statusCode), httpResponse.url?.scheme?.lowercased() == "https" {
                    return .available
                } else {
                    return .unavailable(httpResponse.statusCode)
                }
            }
            return .unavailable(0)
        } catch {
            return .unavailable(0) // Network error
        }
    }

    // MARK: - Header

    var header: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title)
                    .foregroundStyle(.blue)
                Text("Import Blocklists")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)
                Spacer()

                if isCheckingURLs {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                } else {
                    let unavailable = urlStatus.values.filter {
                        if case .unavailable = $0 { return true }
                        return false
                    }.count
                    if unavailable > 0 {
                        Label("\(unavailable) unverified", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else if !urlStatus.isEmpty {
                        Label("\(urlStatus.count) checked", systemImage: "checkmark.circle")
                            .foregroundStyle(Color.saneAccent)
                    }
                    Button(urlStatus.isEmpty ? "Check All" : "Recheck") { checkAllURLs() }
                        .buttonStyle(SaneActionButtonStyle(compact: true))
                        .help("Check availability with all \(BlocklistCatalog.all.count) sources without downloading any lists.")
                        .disabled(isImporting)
                }
            }

            Text(customURL.isEmpty
                ? "Combine lists in one profile. Check All contacts every provider. Import downloads only the lists you select."
                : "Only the custom source will be imported. Clear the custom URL or remove the file to use the lists below.")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Category Section

    func categorySection(_ category: BlocklistCategory) -> some View {
        let sources = BlocklistCatalog.sources(for: category)
        let isExpanded = expandedCategories.contains(category)
        let selectedInCategory = customURL.isEmpty ? sources.filter { selectedSources.contains($0.id) }.count : 0

        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isExpanded {
                        expandedCategories.remove(category)
                    } else {
                        expandedCategories.insert(category)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: category.icon)
                        .font(.body)
                        .foregroundStyle(categoryColor(category))
                        .frame(width: 24, height: 16)

                    Text(category.rawValue)
                        .fontWeight(.medium)
                        .foregroundColor(.white)

                    if selectedInCategory > 0 {
                        Text("\(selectedInCategory)")
                            .font(.system(size: 13, weight: .semibold))
                            .fontWeight(.semibold)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(categoryColor(category).opacity(0.2))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 12)
                .frame(height: 40) // the count badge must not make one row taller
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(isExpanded ? "Collapse" : "Expand") \(category.rawValue)")
            .accessibilityHint("\(sources.count) blocklists, \(selectedInCategory) selected")

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(sources) { source in
                        blocklistRow(source, showsRecommended: category != .recommended)
                        if source.id != sources.last?.id {
                            Divider().padding(.leading, 44)
                        }
                    }
                }
                .background(colorScheme == .dark ? Color.white.opacity(0.03) : Color.black.opacity(0.02))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    func blocklistRow(_ source: BlocklistSource, showsRecommended: Bool) -> some View {
        let isSelected = customURL.isEmpty && selectedSources.contains(source.id)
        let status = urlStatus[source.id]
        let isUnavailable = if case .unavailable = status {
            true
        } else {
            false
        }

        return Button {
            // A failed HEAD request does not prove the download will fail.
            // Always allow deselection, including the preselected lists.
            if isSelected {
                selectedSources.remove(source.id)
            } else {
                selectedSources.insert(source.id)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.blue : Color.white.opacity(isUnavailable ? 0.9 : 1))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(source.name)
                            .font(.body)
                            .fontWeight(.medium)
                            .foregroundColor(.white)

                        if showsRecommended, source.isRecommended, !isUnavailable {
                            Text("Recommended")
                                .font(.system(size: 13, weight: .semibold))
                                .fontWeight(.semibold)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.2))
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                    }

                    Text(source.description)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(2)
                }

                Spacer()

                Text(source.estimatedEntries)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.saneAccent.opacity(0.28))
                    .clipShape(Capsule())

                urlStatusBadge(for: status)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!customURL.isEmpty)
        .opacity(isUnavailable ? 0.92 : 1.0)
        .accessibilityLabel("\(source.name), \(isSelected ? "selected" : "not selected")\(isUnavailable ? ", availability unverified" : "")")
        .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this blocklist")
    }

    @ViewBuilder
    func urlStatusBadge(for status: URLCheckStatus?) -> some View {
        switch status {
        case .checking:
            ProgressView()
                .scaleEffect(0.6)
                .frame(width: 20, height: 20)
        case .available:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.green)
                .help("This list is online and ready to import")
        case let .unavailable(code):
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                    .help("Could not verify availability. You can still try importing this list.")
                if code > 0 {
                    Text("\(code)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                }
            }
        case .none:
            EmptyView()
        }
    }

    // MARK: - Custom URL Section

    var customURLSection: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation {
                    showingCustomURL.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.body)
                        .foregroundStyle(.blue)
                        .frame(width: 24, height: 16)

                    Text("Custom URL or File")
                        .fontWeight(.medium)
                        .foregroundColor(.white)

                    Spacer()

                    Image(systemName: showingCustomURL ? "chevron.down" : "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showingCustomURL ? "Hide custom URL and file input" : "Show custom URL and file input")

            if showingCustomURL {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if let chosenFileURL {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .foregroundStyle(.blue)
                                Text(chosenFileURL.lastPathComponent)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(chosenFileURL.path)
                                Spacer(minLength: 4)
                                Button {
                                    clearChosenFile()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                                .help("Remove file")
                                .accessibilityLabel("Remove chosen file")
                            }
                            .padding(8)
                            .background(colorScheme == .dark ? Color.black.opacity(0.2) : Color.white)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.24), lineWidth: 1))
                        } else {
                            TextField("Custom blocklist URL", text: $customURL, prompt: Text(verbatim: "https://example.com/hosts.txt"))
                                .textFieldStyle(.plain)
                                .padding(8)
                                .background(colorScheme == .dark ? Color.black.opacity(0.2) : Color.white)
                                .cornerRadius(6)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.24), lineWidth: 1))
                                .accessibilityLabel("Custom blocklist URL")
                                .accessibilityIdentifier("custom-blocklist-url")
                        }

                        Button("Choose File…") {
                            chooseFile()
                        }
                        .buttonStyle(SaneActionButtonStyle(compact: true))
                        .help("Import a hosts file or a list with one domain per line")
                        .accessibilityIdentifier("choose-blocklist-file")
                    }

                    if !customURL.isEmpty, Self.customImportURL(customURL, chosenFile: chosenFileURL) == nil {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.orange)
                            Text(Self.isInsecureURL(customURL) ? "Only HTTPS URLs are supported." : "Enter an HTTPS address without login details, or choose a file.")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)
                                .accessibilityIdentifier("https-url-warning")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - File Import

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a hosts file or a blocklist with one domain per line"
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chosenFileURL = url
        customURL = url.absoluteString
        selectedSources.removeAll()
    }

    func clearChosenFile() {
        chosenFileURL = nil
        customURL = ""
    }

    // MARK: - Helpers

    func categoryColor(_ category: BlocklistCategory) -> Color {
        switch category {
        case .recommended: .saneWarning
        case .adsTrackers: .saneAccent
        case .malwareSecurity: .saneError
        case .privacy: .indigo
        case .socialMedia: .blue
        case .gambling: .yellow
        case .fakeNews: .brown
        case .adult: .gray
        }
    }
}
