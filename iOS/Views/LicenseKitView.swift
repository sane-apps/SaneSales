import SwiftUI
import UniformTypeIdentifiers

struct LicenseKitView: View {
    let manager: SalesManager
    @Environment(\.dismiss) private var dismiss
    @State private var activity: LicenseKitActivity?
    @State private var choosing = false
    @State private var loading = false
    @State private var problem: String?
    @State private var removing = false
    private let source = LicenseKitSource()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Import License Kit JSON") { choosing = true }
                        .disabled(loading)
                    if loading { ProgressView() }
                    if let problem { Text(problem) }
                } footer: {
                    Text("Choose the file from License Kit’s export-sales tool. Each import replaces the copy on this device. Your server stays unchanged.")
                }
                if let activity {
                    let stripe = StripeIndex(orders: manager.orders, catalog: manager.products)
                    Section {
                        LabeledContent("Live orders", value: String(activity.orders.count))
                        LabeledContent("Activations", value: String(activity.activations))
                        Button("Remove activity", role: .destructive) { removing = true }
                    } footer: {
                        Text("Activations include imported licenses. Only Stripe contributes these sales to revenue.")
                    }
                    ForEach(activity.orders) { order in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: "\(stripe.name(for: order)) #\(order.id)").bold()
                            let date = String(order.createdAt.prefix(10))
                            if order.activations == 1 {
                                Text("\(date) · 1 activation")
                            } else {
                                Text("\(date) · \(order.activations) activations")
                            }
                            if let sale = stripe.order(for: order) {
                                Text("Stripe · \(sale.displayTotal)").foregroundStyle(.secondary)
                                if sale.isRefunded {
                                    Text(sale.netTotal == 0 ? "Refunded" : "Partially refunded")
                                } else if order.refundedAt != nil {
                                    Text("Refund recorded in License Kit")
                                }
                            } else {
                                if let total = order.displayTotal { Text(total) }
                                if order.refundedAt != nil { Text("Refunded") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("License Kit")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(loading)
                }
            }
            .task {
                do {
                    activity = try source.load()
                } catch {
                    problem = "Couldn’t read the saved activity."
                }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
                guard case let .success(url) = result else { return }
                loading = true
                Task {
                    defer { loading = false }
                    do {
                        activity = try await source.replace(from: url)
                        problem = nil
                    } catch {
                        problem = "Import failed. Choose a complete License Kit export."
                    }
                }
            }
            .confirmationDialog("Remove activity from this device?", isPresented: $removing, titleVisibility: .visible) {
                Button("Remove activity", role: .destructive) {
                    do {
                        try FileManager.default.removeItem(at: source.file)
                        activity = nil
                        problem = nil
                    } catch {
                        problem = "Couldn’t remove the saved activity."
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 440)
        #endif
    }
}
