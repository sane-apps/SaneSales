import Foundation

struct LicenseKitActivity: Codable, Sendable {
    struct Checkout: Codable, Identifiable, Sendable {
        let id: String
        let product: String
        let createdAt: String
        let refundedAt: String?
        let activations: Int
        let amountTotal: Int?
        let currency: String?
        let paymentIntent: String?
        let chargeId: String?
        let productId: String?
        let priceId: String?

        var displayTotal: String? {
            guard let amountTotal, let code = currency?.uppercased() else { return nil }
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = code
            let exponent = Int16(-formatter.maximumFractionDigits)
            let total = NSDecimalNumber(value: amountTotal).multiplying(byPowerOf10: exponent)
            return formatter.string(from: total)
        }
    }

    let orders: [Checkout]
    let activations: Int
    let next: String?

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let snapshot = try decoder.decode(Self.self, from: data)
        guard snapshot.next == nil, snapshot.activations >= 0,
              Set(snapshot.orders.map(\.id)).count == snapshot.orders.count,
              snapshot.orders.allSatisfy({ !$0.id.isEmpty && !$0.product.isEmpty && $0.activations >= 0 })
        else { throw CocoaError(.fileReadCorruptFile) }
        return snapshot
    }
}

struct LicenseKitSource: Sendable {
    let file: URL

    init(directory: URL = .applicationSupportDirectory) {
        file = directory.appending(path: "SaneSales/LicenseKit.json")
    }

    func load() throws -> LicenseKitActivity? {
        do {
            return try LicenseKitActivity.decode(Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func replace(from url: URL) async throws -> LicenseKitActivity {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let snapshot = try LicenseKitActivity.decode(Data(contentsOf: url))
        try LocalSalesFile.save(snapshot, to: file)
        return snapshot
    }
}

struct StripeIndex {
    private var byCharge = [String: Order]()
    private var byIntent = [String: Order]()
    private var products = [String: String]()
    private var prices = [String: String]()

    init(orders: [Order], catalog: [Product]) {
        for order in orders where order.provider == .stripe {
            byCharge[order.id] = order
            if let intent = order.stripePaymentIntentID { byIntent[intent] = order }
        }
        for item in catalog where item.provider == .stripe {
            if let id = item.stripeProductID { products[id] = item.name }
            if let id = item.stripeDefaultPrice { prices[id] = item.name }
        }
    }

    func order(for checkout: LicenseKitActivity.Checkout) -> Order? {
        if let id = checkout.chargeId { return byCharge[id] }
        return checkout.paymentIntent.flatMap { byIntent[$0] }
    }

    func name(for checkout: LicenseKitActivity.Checkout) -> String {
        checkout.priceId.flatMap { prices[$0] } ?? checkout.productId.flatMap { products[$0] } ?? checkout.product
    }
}
