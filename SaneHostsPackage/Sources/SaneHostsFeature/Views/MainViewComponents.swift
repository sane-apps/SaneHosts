import AppKit
import SaneUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Quick Action Button

struct QuickActionButton: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    let isPro: Bool?
    let action: () -> Void

    init(
        title: String,
        subtitle: String,
        icon: String,
        color: Color,
        isPro: Bool? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.color = color
        self.isPro = isPro
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(isPro == false ? .white : color)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .fontWeight(.medium)
                        .foregroundColor(.white)
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                if isPro == false {
                    ProLockBadge()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .accessibilityLabel(title)
        .accessibilityHint(isPro == false ? "\(subtitle) - Paid feature" : subtitle)
    }
}

// MARK: - Pro Lock Badge

/// Teal lock + paid-access badge used on gated actions.
struct ProLockBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.system(size: 13, weight: .semibold))
            Text("Paid")
                .font(.system(size: 13, weight: .semibold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.teal.opacity(0.28))
        .clipShape(Capsule())
    }
}

struct TrialCountdownCard: View {
    let title: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "clock.badge.checkmark")
                Text(title)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)

            Text("Buy once before the trial ends or SaneHosts stops.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2) // the sidebar sets a limit of one line, which cut this sentence
                .fixedSize(horizontal: false, vertical: true)

            Button("Buy SaneHosts") {
                action()
            }
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color.saneAccent)
            .accessibilityIdentifier("sanehosts-trial-upgrade")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Profile Row

struct ProfileRowView: View {
    let profile: Profile
    @AppStorage(ProtectionLock.enabledKey) private var protectionLocked = false

    var body: some View {
        HStack(spacing: 12) {
            ProfileColorDot(color: profile.colorTag)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(profile.name)
                        .font(.body)
                        .fontWeight(profile.isActive ? .semibold : .regular)
                        .foregroundColor(.white)
                        .lineLimit(1)

                    if profile.isActive, protectionLocked {
                        Image(systemName: "lock.fill")
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .help("Protection lock is on")
                            .accessibilityLabel("Protection lock on")
                    }

                    if case let .remote(url, _) = profile.source {
                        Image(systemName: url.isFileURL ? "doc" : SaneIcons.profileRemote)
                            .font(.subheadline)
                            .foregroundStyle(Color.saneAccent)
                    } else if profile.source.isMerged {
                        Image(systemName: "arrow.triangle.merge")
                            .font(.subheadline)
                            .foregroundStyle(.indigo)
                    }
                }

                Text(entrySummary)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
            }

            Spacer()

            if profile.isActive {
                StatusBadge("Active", color: .saneSuccess, icon: SaneIcons.success)
            }
        }
        .padding(.vertical, 5)
    }

    private var entrySummary: String {
        let count = profile.entryCount
        if count == 0 {
            return "Empty"
        } else if count == 1 {
            return "1 entry"
        } else {
            // Use compact notation for large numbers (10K instead of 10000)
            let formatted = count.formatted(.number.notation(.compactName))
            return "\(formatted) entries"
        }
    }
}

// MARK: - Multi-Select Detail View

struct MultiSelectDetailView: View {
    let profiles: [Profile]
    let onMerge: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var totalEntries: Int {
        profiles.reduce(0) { $0 + $1.entryCount }
    }

    private var hasActiveProfile: Bool {
        profiles.contains(where: \.isActive)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.blue)

                    Text("\(profiles.count) Profiles Selected")
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)

                    Text(totalEntriesSummary)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Selected")
                        .font(.system(size: 13, weight: .semibold))
                        .fontWeight(.medium)
                        .foregroundColor(.white)
                        .padding(.leading, 4)

                    VStack(spacing: 0) {
                        ForEach(profiles) { profile in
                            HStack(spacing: 10) {
                                ProfileColorDot(color: profile.colorTag)

                                Text(profile.name)
                                    .foregroundColor(.white)
                                    .lineLimit(1)

                                Spacer()

                                if profile.isActive {
                                    StatusBadge("Active", color: .saneSuccess, icon: SaneIcons.success)
                                }

                                Text(profile.entryCount.formatted(.number.notation(.compactName)))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            if profile.id != profiles.last?.id {
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.08), lineWidth: 1)
                    )
                }
                .frame(maxWidth: 400)

                VStack(spacing: 12) {
                    Button(action: onMerge) {
                        HStack {
                            Image(systemName: "arrow.triangle.merge")
                            Text("Merge into New Profile")
                        }
                    }
                    .buttonStyle(SaneActionButtonStyle(prominent: true))
                    .accessibilityLabel("Merge into new profile")

                    HStack(spacing: 12) {
                        Button(action: onExport) {
                            HStack {
                                Image(systemName: SaneIcons.export).frame(height: 16)
                                Text("Export All")
                            }
                        }
                        .buttonStyle(SaneActionButtonStyle())
                        .accessibilityLabel("Export all selected profiles")

                        Button(role: .destructive, action: onDelete) {
                            HStack {
                                Image(systemName: SaneIcons.remove).frame(height: 16)
                                Text("Delete Selected")
                            }
                        }
                        .buttonStyle(SaneActionButtonStyle(destructive: true))
                        .disabled(hasActiveProfile)
                        .accessibilityLabel("Delete selected profiles")
                    }

                    if hasActiveProfile {
                        Text("Cannot delete active profiles")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                    }
                }
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    private var totalEntriesSummary: String {
        let formatted = totalEntries.formatted(.number.notation(.compactName))
        return "\(formatted) total entries"
    }
}
