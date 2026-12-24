#if os(macOS) && !APP_STORE
    import Foundation
    import SaneUI

    /// Donate copy for the direct download only. Without it the shared welcome screen offered a 14-day trial
    /// and the License page showed a button with no words. The App Store build never compiles it:
    /// Apple does not allow links to outside payment pages (guideline 3.1.1).
    enum DirectSupport {
        @MainActor
        static func install() {
            SaneDirectSupportCopy.current = SaneDirectSupportCopy(
                buttonTitle: "Donate",
                buttonHelp: "Donate on GitHub Sponsors",
                accessibilityLabel: "Donate",
                destinationURL: OpenSourceRelease.donationURL,
                aboutRowTitle: "Donate",
                freeAppTitle: "SaneSales is free",
                freeAppDetail: "Every feature stays unlocked. Donate only if you want to support it.",
                welcomeIncludedDetail: "Every feature is included. Donate only if you want to support it.",
                expiredOpenSourceDetail: "Every feature stays unlocked. Donate only if you want to support it.",
                expiredCardTitle: "Donate",
                expiredCardSubtitle: "Optional. The app stays free."
            )
        }
    }
#endif
