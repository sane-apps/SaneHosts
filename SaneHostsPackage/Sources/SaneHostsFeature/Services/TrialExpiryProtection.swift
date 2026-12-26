import Foundation
import SaneUI

/// When the 14-day trial ends, protection must actually stop.
/// Leaving an active profile in /etc/hosts would be free forever.
public enum TrialExpiryProtection {
    public enum Outcome: Sendable {
        case off, retry, skipped
    }

    @MainActor
    public static func deactivateIfNeeded(
        licenseService: LicenseService,
        store: ProfileStore,
        hostsService: HostsService = .shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> Outcome {
        guard environment["SANEHOSTS_CUSTOMER_UI_FIXTURE"] != "1" else { return .skipped }
        guard licenseService.hasExpiredProTrial, !licenseService.credentialUnreadable else { return .skipped }
        return await stopProtection(store: store, hostsService: hostsService)
    }

    @MainActor
    static func stopProtection(store: ProfileStore, hostsService: HostsService) async -> Outcome {
        // This can run before the window has loaded the profiles.
        if store.profiles.isEmpty || store.isLoading {
            await store.load()
        }
        guard store.error == nil, store.unreadableProfiles.isEmpty else { return .skipped }
        do {
            try await ProtectionController.deactivate(requireUnlock: false, store: store, hosts: hostsService, onlyOwnedRules: true)
            return try await hostsService.fileHasSaneHostsRules() ? .retry : .off
        } catch is ForeignProtection {
            return .skipped
        } catch {
            return .retry
        }
    }
}
