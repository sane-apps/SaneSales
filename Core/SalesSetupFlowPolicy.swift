import Foundation

enum SalesSetupFlowPolicy {
    static let startupLoadingTimeout: TimeInterval = 4

    static func welcomeOverride(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool? {
        if arguments.contains("--force-onboarding") {
            return false
        }

        if arguments.contains("--skip-onboarding") || environment["SANEAPPS_SKIP_ONBOARDING"] == "1" {
            return true
        }

        return nil
    }

    static func hasUsableContent(ordersCount: Int, productsCount: Int) -> Bool {
        ordersCount > 0 || productsCount > 0
    }

    static func shouldTreatInitialRefreshFailureAsConnectionFailure(
        error: SalesAPIError?,
        ordersCount: Int,
        productsCount: Int
    ) -> Bool {
        error != nil && !hasUsableContent(ordersCount: ordersCount, productsCount: productsCount)
    }

    static func shouldShowStartupLoading(
        isWaitingForPurchaseState: Bool,
        hasTimedOut: Bool = false,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard welcomeOverride(arguments: arguments, environment: environment) == nil else {
            return false
        }

        return isWaitingForPurchaseState && !hasTimedOut
    }

    static func shouldShowInitialSetup(
        hasSeenWelcome: Bool,
        demoModeEnabled: Bool,
        hasConnectedProviders: Bool,
        hasAnyData: Bool,
        hasError: Bool,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if arguments.contains("--force-onboarding") {
            return true
        }

        if arguments.contains("--skip-onboarding") || environment["SANEAPPS_SKIP_ONBOARDING"] == "1" {
            return false
        }

        if arguments.contains("--demo") || demoModeEnabled {
            return false
        }

        guard hasSeenWelcome || hasConnectedProviders else {
            return true
        }

        if hasError && !hasAnyData {
            return true
        }

        return false
    }
}
