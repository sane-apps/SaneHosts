import SwiftUI

public struct ContentView: View {
    var licenseService: LicenseService
    @State private var tutorial = TutorialState.shared

    public var body: some View {
        ZStack {
            MainView(licenseService: licenseService)

            if tutorial.isActive {
                CoachMarkOverlay(tutorial: tutorial)
            }
        }
        .onAppear {
            let isCustomerUIFixture = ProcessInfo.processInfo.environment["SANEHOSTS_CUSTOMER_UI_FIXTURE"] == "1"
            if !TutorialState.hasCompletedTutorial, !isCustomerUIFixture {
                tutorial.startTutorial()
            }
        }
    }

    public init(licenseService: LicenseService) {
        self.licenseService = licenseService
    }
}

/// Convenience initializer for previews
public extension ContentView {
    init() {
        licenseService = LicenseService(
            appName: "SaneHosts",
            checkoutURL: LicenseService.directCheckoutURL(appSlug: "sanehosts"),
            keychain: SaneHostsLicenseKeychain.makeService(),
            proTrial: .init(storageKeyPrefix: "sanehosts.pro_trial")
        )
    }
}
