import SaneUI
import SwiftUI

struct ProviderConnectionSheet: View {
    @Environment(SalesManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    let provider: SalesProviderType

    @State private var apiKey = ""
    @State private var isValidating = false
    @State private var showError = false
    @State private var errorTitle = ""
    @State private var errorMessage = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: provider.icon)
                    .font(.system(size: 40))
                    .foregroundStyle(provider.brandColor)
                    .padding(.top, 20)

                Text("Connect \(provider.displayName) Account")
                    .font(.title3.weight(.semibold))

                VStack(alignment: .leading, spacing: 8) {
                    SecureField("API Key", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                    #endif

                    Text(keyHelpText)
                        .font(.saneCallout)
                        .foregroundStyle(Color.textMuted)

                    Text("Reads your existing sales data. Nothing is modified.")
                        .font(.saneFootnote)
                        .foregroundStyle(.white)

                    Text("Saved in iCloud Keychain so your own Apple devices can reconnect automatically.")
                        .font(.saneFootnote)
                        .foregroundStyle(.white)
                }
                .padding(.horizontal)

                Spacer()
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isValidating {
                        ProgressView()
                            .tint(.salesGreen)
                    } else {
                        Button("Save") {
                            saveKey()
                        }
                        .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .tint(.salesGreen)
                    }
                }
            }
            .alert(errorTitle, isPresented: $showError) {
                Button("OK") {}
            } message: {
                Text(errorMessage)
            }
        }
    }

    private var keyHelpText: String {
        switch provider {
        case .lemonSqueezy: return "lemonsqueezy.com \u{2192} Settings \u{2192} API"
        case .gumroad: return "gumroad.com \u{2192} Settings \u{2192} Advanced \u{2192} Applications"
        case .paddle: return "Use a live Paddle Billing API key with transaction.read permission."
        case .polar: return "Use a Polar organization token with orders:read permission."
        case .stripe: return "dashboard.stripe.com \u{2192} Developers \u{2192} API keys (use Secret key)"
        }
    }

    private func saveKey() {
        isValidating = true
        let normalizedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        Task {
            let success: Bool = switch provider {
            case .lemonSqueezy:
                await manager.setLemonSqueezyAPIKey(normalizedKey)
            case .gumroad:
                await manager.setGumroadAPIKey(normalizedKey)
            case .stripe:
                await manager.setStripeAPIKey(normalizedKey)
            case .paddle, .polar:
                await manager.connectBilling(provider, key: normalizedKey)
            }

            isValidating = false

            if success {
                dismiss()
            } else {
                switch manager.error {
                case .invalidAPIKey:
                    errorTitle = "Invalid API Key"
                    errorMessage = "The server rejected this key. Check it and try again."
                case .networkError:
                    errorTitle = "Connection Failed"
                    errorMessage = "Couldn't reach the server. Check your internet connection and try again."
                case .rateLimited:
                    errorTitle = "Rate Limited"
                    errorMessage = "Too many requests. Wait a moment and try again."
                case let .serverError(code):
                    errorTitle = "Server Error"
                    errorMessage = "The server returned an error (\(code)). Try again later."
                case let .proRequired(feature):
                    errorTitle = "Pro Required"
                    errorMessage = "\(feature) requires Pro."
                case .decodingError:
                    errorTitle = "Provider Response Changed"
                    errorMessage = "The key worked, but the provider returned data this build could not read. Try again from Settings or wait for the next update."
                default:
                    errorTitle = "Connection Failed"
                    errorMessage = "Could not connect with that key. Check it and try again."
                }
                showError = true
            }
        }
    }
}

struct LemonHistoryView: View {
    @Environment(SalesManager.self) private var manager
    @State private var confirmingRemoval = false
    let disconnect: () -> Void

    private var hasLiveKey: Bool {
        manager.isLemonSqueezyConnected && !manager.isDemoModeActive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if manager.isHistoryOnly {
                Label("Lemon Squeezy history (read-only)", systemImage: "archivebox")
                    .font(.saneSubheadlineBold)
            }
            if manager.isDemoModeActive {
                Text("Exit demo mode to manage your saved orders.")
            } else if manager.historyCount > 0 {
                Text("Saved orders on this device (\(manager.historyCount))")
            } else if manager.isHistoryOnly {
                Text("No orders saved on this device.")
            } else if hasLiveKey {
                Text("Keep all your Lemon Squeezy orders on this device, even after you disconnect.")
            } else {
                Text("Connect Lemon Squeezy to save your order history on this device.")
            }
            if !manager.isDemoModeActive, let message = manager.historyMessage {
                Text(message)
            }
            if manager.isImportingHistory {
                ProgressView("Saving orders…")
            } else if !manager.isDemoModeActive && (manager.historyCount > 0 || hasLiveKey) {
                HStack {
                    if hasLiveKey {
                        if manager.isHistoryOnly {
                            Button("Disconnect", role: .destructive, action: disconnect)
                        } else {
                            Button(manager.historyCount > 0 ? "Update history" : "Save all orders") {
                                Task { await manager.importLemonHistory() }
                            }
                            .accessibilityIdentifier("settings.history.import")
                        }
                    }
                    if manager.historyCount > 0 {
                        Button("Remove history", role: .destructive) {
                            confirmingRemoval = true
                        }
                        .accessibilityIdentifier("settings.history.remove")
                    }
                }
                .buttonStyle(SaneActionButtonStyle(compact: true))
            }
        }
        .font(.saneCallout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .confirmationDialog("Remove saved Lemon Squeezy history?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("Remove history", role: .destructive) {
                manager.forgetLemonHistory()
            }
        } message: {
            Text("This removes the saved copy from this device. You may be unable to download it again.")
        }
    }
}

struct LicenseKitSettingsRow: View {
    @Environment(SalesManager.self) private var manager
    @State private var showingKit = false

    var body: some View {
        HStack {
            Label("License Kit", systemImage: "key.fill")
                .font(.saneSubheadline)
            Spacer()
            Button("View activity") {
                showingKit = true
            }
            .buttonStyle(SaneActionButtonStyle())
            .accessibilityIdentifier("settings.licenseKit.open")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .sheet(isPresented: $showingKit) {
            LicenseKitView(manager: manager)
        }
    }
}
