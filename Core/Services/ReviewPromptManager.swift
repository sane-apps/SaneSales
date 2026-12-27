import Foundation
import StoreKit

/// Manages App Store review prompts with rate limiting.
/// Requests review after positive moments (e.g., successful data sync, export).
@MainActor
final class ReviewPromptManager {
    // MARK: - Configuration

    /// App Store app ID for SaneSales.
    static let appStoreID = "6759010976"

    /// Minimum days between review prompts.
    private static let minimumDaysBetweenPrompts = 60

    /// Minimum positive events before first prompt.
    private static let minimumEventsBeforePrompt = 3

    /// Maximum prompts per year (Apple's guideline is 3 per 365 days).
    private static let maxPromptsPerYear = 3

    // MARK: - Storage Keys

    private static let lastPromptDateKey = "sanesales.review.lastPromptDate"
    private static let promptCountKey = "sanesales.review.promptCount"
    private static let positiveEventCountKey = "sanesales.review.positiveEventCount"
    private static let promptYearKey = "sanesales.review.promptYear"

    // MARK: - State

    private let userDefaults: UserDefaults

    // MARK: - Initialization

    init(userDefaults: UserDefaults = SalesStorage.preferences) {
        self.userDefaults = userDefaults
    }

    // MARK: - Positive Events

    /// Record a positive event (successful sync, export, etc.).
    /// Call this after positive user moments.
    func recordPositiveEvent() {
        let count = userDefaults.integer(forKey: Self.positiveEventCountKey)
        userDefaults.set(count + 1, forKey: Self.positiveEventCountKey)
    }

    /// Request review if conditions are met.
    /// Should be called after positive moments like successful data sync.
    func requestReviewIfAppropriate() {
        guard shouldRequestReview() else { return }

        #if os(iOS)
            if let scene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            {
                SKStoreReviewController.requestReview(in: scene)
                recordPrompt()
            }
        #elseif os(macOS)
            SKStoreReviewController.requestReview()
            recordPrompt()
        #endif
    }

    // MARK: - App Store Review URL

    /// URL to the App Store review page for SaneSales.
    static var appStoreReviewURL: URL {
        URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")!
    }

    /// Open the App Store review page directly.
    func openAppStoreReview() {
        #if os(iOS)
            UIApplication.shared.open(Self.appStoreReviewURL)
        #elseif os(macOS)
            NSWorkspace.shared.open(Self.appStoreReviewURL)
        #endif
    }

    // MARK: - Private

    private func shouldRequestReview() -> Bool {
        let now = Date()
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: now)

        // Reset yearly counter if needed
        let storedYear = userDefaults.integer(forKey: Self.promptYearKey)
        if storedYear != currentYear {
            userDefaults.set(currentYear, forKey: Self.promptYearKey)
            userDefaults.set(0, forKey: Self.promptCountKey)
        }

        // Check yearly limit
        let promptCount = userDefaults.integer(forKey: Self.promptCountKey)
        guard promptCount < Self.maxPromptsPerYear else { return false }

        // Check minimum positive events
        let eventCount = userDefaults.integer(forKey: Self.positiveEventCountKey)
        guard eventCount >= Self.minimumEventsBeforePrompt else { return false }

        // Check time since last prompt
        if let lastPromptDate = userDefaults.object(forKey: Self.lastPromptDateKey) as? Date {
            let daysSinceLastPrompt = calendar.dateComponents([.day], from: lastPromptDate, to: now).day ?? 0
            guard daysSinceLastPrompt >= Self.minimumDaysBetweenPrompts else { return false }
        }

        return true
    }

    private func recordPrompt() {
        userDefaults.set(Date(), forKey: Self.lastPromptDateKey)
        let count = userDefaults.integer(forKey: Self.promptCountKey)
        userDefaults.set(count + 1, forKey: Self.promptCountKey)
        // Reset positive events after a prompt
        userDefaults.set(0, forKey: Self.positiveEventCountKey)
    }

    /// Reset all review tracking state (for testing).
    func reset() {
        userDefaults.removeObject(forKey: Self.lastPromptDateKey)
        userDefaults.removeObject(forKey: Self.promptCountKey)
        userDefaults.removeObject(forKey: Self.positiveEventCountKey)
        userDefaults.removeObject(forKey: Self.promptYearKey)
    }
}

#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif
