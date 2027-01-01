import StoreKit
import SwiftUI

/// Paywall sheet for SaneSales Pro unlock.
/// Shows Pro features, StoreKit-loaded price, and restore purchases.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(StoreKitManager.self) private var storeKit

    @State private var isPurchasing = false
    @State private var showError = false
    @State private var errorMessage = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    headerSection
                    featuresSection
                    pricingSection
                    restoreSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 40)
            }
            .background(SaneBackground().ignoresSafeArea())
            .navigationTitle("SaneSales Pro")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                    }
                }
                .alert("Purchase Error", isPresented: $showError) {
                    Button("OK") {}
                } message: {
                    Text(errorMessage)
                }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 16) {
            Image(systemName: "crown.fill")
                .font(.system(size: 56))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.yellow, .orange],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            Text("Unlock SaneSales Pro")
                .font(.title.weight(.bold))
                .foregroundStyle(.white)

            Text("Track all your sales in one private app")
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Features

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pro Features")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.bottom, 4)

            ForEach(proFeatures, id: \.title) { feature in
                featureRow(icon: feature.icon, title: feature.title, description: feature.description)
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.white.opacity(0.08))
        )
    }

    private func featureRow(icon: String, title: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Color.salesGreen)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                Text(description)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private var proFeatures: [(icon: String, title: String, description: String)] {
        [
            ("link.badge.plus", "Multiple Providers", "Connect LemonSqueezy, Gumroad, and Stripe simultaneously"),
            ("chart.line.uptrend.xyaxis", "Revenue Charts", "Visualize revenue trends with interactive charts"),
            ("list.bullet.rectangle", "Full Order History", "Browse and search all your orders"),
            ("tablecells", "CSV Export", "Export sales data as CSV for spreadsheets"),
            ("menubar.rectangle", "Menu Bar", "Quick revenue glance from your menu bar"),
            ("widget.small", "Widgets", "Revenue widgets for Desktop, Notification Center, and Watch"),
        ]
    }

    // MARK: - Pricing

    private var pricingSection: some View {
        VStack(spacing: 16) {
            if storeKit.isLoading {
                ProgressView()
                    .tint(.white)
            } else if let product = storeKit.proProduct {
                VStack(spacing: 8) {
                    Text(product.displayPrice)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    Text("One-time purchase")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                }

                Button {
                    Task { await purchase() }
                } label: {
                    HStack {
                        if isPurchasing {
                            ProgressView()
                                .tint(.black)
                        } else {
                            Text("Unlock Pro")
                                .fontWeight(.semibold)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.salesGreen)
                    .foregroundStyle(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .disabled(isPurchasing)
                .accessibilityIdentifier("paywall.purchaseButton")
            } else {
                Text("Unable to load pricing")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))

                Button("Retry") {
                    Task { await storeKit.loadProducts() }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: - Restore

    private var restoreSection: some View {
        VStack(spacing: 12) {
            Button {
                Task { await restore() }
            } label: {
                Text("Restore Purchases")
                    .font(.subheadline)
                    .foregroundStyle(Color.salesGreen)
            }
            .disabled(storeKit.isLoading)
            .accessibilityIdentifier("paywall.restoreButton")

            Text("Already purchased? Restore to unlock.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    // MARK: - Actions

    private func purchase() async {
        isPurchasing = true
        let success = await storeKit.purchasePro()
        isPurchasing = false

        if success {
            dismiss()
        } else if let error = storeKit.purchaseError {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func restore() async {
        await storeKit.restorePurchases()

        if storeKit.hasPurchasedPro {
            dismiss()
        } else if storeKit.purchaseError != nil {
            errorMessage = "Could not restore purchases. Please try again."
            showError = true
        } else {
            errorMessage = "No previous purchases found."
            showError = true
        }
    }
}

#if DEBUG
    #Preview {
        PaywallView()
            .environment(StoreKitManager())
    }
#endif
