import Foundation
import SaneUI

/// When the 14-day trial ends, protection must actually stop.
/// Leaving an active profile in /etc/hosts would be free forever.
public enum TrialExpiryProtection {
    @MainActor
    public static func deactivateIfNeeded(
        licenseService: LicenseService,
        store: ProfileStore,
        hostsService: HostsService = .shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async {
        guard environment["SANEHOSTS_CUSTOMER_UI_FIXTURE"] != "1" else { return }
        guard licenseService.hasExpiredProTrial else { return }
        await stopProtection(store: store, hostsService: hostsService)
    }

    @MainActor
    static func stopProtection(store: ProfileStore, hostsService: HostsService) async {
        // This can run before the window has loaded the profiles.
        if store.profiles.isEmpty {
            await store.load()
        }
        let hasActive = store.activeProfile != nil || store.profiles.contains(where: \.isActive)
        guard hasActive else { return }

        do {
            try await ProtectionController.deactivate(requireUnlock: false, store: store, hosts: hostsService)
        } catch {
            // Next launch retries while a profile is still marked active.
        }
    }
}
