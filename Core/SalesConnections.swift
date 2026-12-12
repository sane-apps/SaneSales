import Foundation

extension SalesProviderType {
    static let billing: [SalesProviderType] = [.paddle, .polar]
    var billingAccount: String { "\(rawValue)-api-key" }
}

extension SalesManager {
    // MARK: - LemonSqueezy Key Management

    func setLemonSqueezyAPIKey(_ key: String) async -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            error = .invalidAPIKey
            return false
        }

        guard !isHistoryOnly, allowProviderConnection(.lemonSqueezy) else {
            return false
        }

        let provider = LemonSqueezyProvider(apiKey: normalizedKey)
        do {
            let valid = try await provider.validateAPIKey(normalizedKey)
            if valid {
                exitDemoModeForLiveProviderConnection()
                KeychainService.save(string: normalizedKey, account: KeychainService.lemonSqueezyAPIKey)
                lemonSqueezyProvider = provider
                isLemonSqueezyConnected = true
                await refresh()
                return true
            }
            error = .invalidAPIKey
            return false
        } catch {
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func removeLemonSqueezyAPIKey() {
        KeychainService.delete(account: KeychainService.lemonSqueezyAPIKey)
        lemonSqueezyProvider = nil
        isLemonSqueezyConnected = false
        Task {
            await removeProviderData(for: .lemonSqueezy)
            reloadWidgets()
        }
    }

    // MARK: - Gumroad Key Management

    func setGumroadAPIKey(_ key: String) async -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            error = .invalidAPIKey
            return false
        }

        guard allowProviderConnection(.gumroad) else {
            return false
        }

        let provider = GumroadProvider(apiKey: normalizedKey)
        do {
            let valid = try await provider.validateAPIKey(normalizedKey)
            if valid {
                exitDemoModeForLiveProviderConnection()
                KeychainService.save(string: normalizedKey, account: KeychainService.gumroadAPIKey)
                gumroadProvider = provider
                isGumroadConnected = true
                await refresh()
                return true
            }
            error = .invalidAPIKey
            return false
        } catch {
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func removeGumroadAPIKey() {
        KeychainService.delete(account: KeychainService.gumroadAPIKey)
        gumroadProvider = nil
        isGumroadConnected = false
        Task {
            await removeProviderData(for: .gumroad)
            reloadWidgets()
        }
    }

    // MARK: - Stripe Key Management

    func setStripeAPIKey(_ key: String) async -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            error = .invalidAPIKey
            return false
        }

        guard allowProviderConnection(.stripe) else {
            return false
        }

        let provider = StripeProvider(apiKey: normalizedKey)
        do {
            let valid = try await provider.validateAPIKey(normalizedKey)
            if valid {
                exitDemoModeForLiveProviderConnection()
                KeychainService.save(string: normalizedKey, account: KeychainService.stripeAPIKey)
                stripeProvider = provider
                isStripeConnected = true
                await refresh()
                return true
            }
            error = .invalidAPIKey
            return false
        } catch {
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func removeStripeAPIKey() {
        KeychainService.delete(account: KeychainService.stripeAPIKey)
        stripeProvider = nil
        isStripeConnected = false
        Task {
            await removeProviderData(for: .stripe)
            reloadWidgets()
        }
    }

    func connectBilling(_ type: SalesProviderType, key: String) async -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SalesProviderType.billing.contains(type), !key.isEmpty else {
            error = .invalidAPIKey
            return false
        }
        guard allowProviderConnection(type) else { return false }
        let provider = BillingProvider(providerType: type, apiKey: key)
        do {
            guard try await provider.validateAPIKey(key),
                  KeychainService.save(string: key, account: type.billingAccount) else {
                error = .invalidAPIKey
                return false
            }
            exitDemoModeForLiveProviderConnection()
            billingProviders[type] = provider
            await refresh()
            return true
        } catch {
            self.error = error as? SalesAPIError ?? .networkError(underlying: error)
            return false
        }
    }

    func disconnectBilling(_ type: SalesProviderType) {
        guard SalesProviderType.billing.contains(type) else { return }
        KeychainService.delete(account: type.billingAccount)
        billingProviders[type] = nil
        Task {
            await removeProviderData(for: type)
            reloadWidgets()
        }
    }

    func importLemonHistory() async {
        guard let provider = lemonSqueezyProvider, !isHistoryOnly, !isImportingHistory,
              !isDemoModeActive, hasLiveProviderAccess else { return }
        isImportingHistory = true
        defer { isImportingHistory = false }
        do {
            let downloaded = try await provider.fetchAllOrders()
            try Task.checkCancellation()
            guard provider === lemonSqueezyProvider, !isDemoModeActive, hasLiveProviderAccess else { return }
            let snapshot = LemonHistory.merge(saved: savedHistory, live: downloaded)
            try archive.save(snapshot)
            savedHistory = snapshot
            orders = LemonHistory.merge(saved: snapshot, live: orders.filter { $0.provider != .lemonSqueezy })
            metrics = SalesMetrics.compute(from: orders)
            SharedStore.writeSalesSnapshot(from: orders)
            reloadWidgets()
            historyMessage = snapshot.count == 1 ? "Saved 1 order on this device." : "Saved \(snapshot.count) orders on this device."
            await cache.cacheOrders(orders)
        } catch {
            historyMessage = "Import failed. Your previous history is unchanged. Try again."
        }
    }

    func forgetLemonHistory() {
        guard !isImportingHistory else { return }
        do {
            try archive.save([])
            savedHistory = []
            historyMessage = "Removed saved history from this device."
            if !isLemonSqueezyConnected || isHistoryOnly {
                Task { await removeProviderData(for: .lemonSqueezy) }
            }
        } catch {
            historyMessage = "Couldn’t remove saved history."
        }
    }
}
