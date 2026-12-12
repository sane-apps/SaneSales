import Foundation

actor BillingProvider: OrderProvider {
    let providerType: SalesProviderType
    private let apiKey: String
    private let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(
        providerType: SalesProviderType,
        apiKey: String,
        load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await URLSession.shared.data(for: request, delegate: BlockBillingRedirects())
        }
    ) {
        self.providerType = providerType
        self.apiKey = apiKey
        self.load = load
    }

    func validateAPIKey(_ key: String) async throws -> Bool {
        do {
            _ = try await fetchPage(key: key, page: 1, after: nil, limit: 1)
            return true
        } catch SalesAPIError.invalidAPIKey {
            return false
        }
    }

    func fetchAllOrders() async throws -> [Order] {
        var orders: [Order] = []
        var ids = Set<String>()
        var page = 1
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let batch = try await fetchPage(key: apiKey, page: page, after: cursor, limit: 100)
            let previousCount = ids.count
            orders.append(contentsOf: batch.orders.filter { ids.insert($0.id).inserted })
            guard batch.hasMore else { return orders }
            guard ids.count > previousCount else { throw malformedBillingData }
            cursor = batch.cursor
            page += 1
        }
    }

    private struct Page {
        let orders: [Order]
        let hasMore: Bool
        let cursor: String?
    }

    private func fetchPage(
        key: String, page: Int, after: String?, limit: Int
    ) async throws -> Page {
        var url: URL
        switch providerType {
        case .paddle:
            url = URL(string: "https://api.paddle.com/transactions")!
            url.append(queryItems: [
                URLQueryItem(name: "status", value: "paid,completed"),
                URLQueryItem(name: "per_page", value: String(min(limit, 30)))
            ])
            if let after { url.append(queryItems: [URLQueryItem(name: "after", value: after)]) }
        case .polar:
            url = URL(string: "https://api.polar.sh/v1/orders/")!
            url.append(queryItems: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "limit", value: String(limit))
            ])
        default:
            throw URLError(.unsupportedURL)
        }

        guard !key.isEmpty else { throw SalesAPIError.invalidAPIKey }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await load(request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw SalesAPIError.invalidAPIKey
        case 429: throw SalesAPIError.rateLimited
        default: throw SalesAPIError.serverError(statusCode: http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if providerType == .paddle {
            let result = try decoder.decode(PaddlePage.self, from: data)
            let orders = try result.data.map { try $0.order() }
            return Page(orders: orders, hasMore: result.meta.pagination.hasMore, cursor: result.data.last?.id)
        }
        let result = try decoder.decode(PolarPage.self, from: data)
        return Page(orders: try result.items.map { try $0.order() }, hasMore: page < result.pagination.maxPage, cursor: nil)
    }
}

private final class BlockBillingRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct PaddlePage: Decodable {
    struct Meta: Decodable {
        struct Pagination: Decodable { let hasMore: Bool }
        let pagination: Pagination
    }

    struct Transaction: Decodable {
        struct Details: Decodable {
            struct Totals: Decodable { let grandTotal: String }
            struct Line: Decodable {
                struct Product: Decodable { let name: String }
                let product: Product?
            }

            let totals: Totals
            let adjustedTotals: Totals
            let lineItems: [Line]
        }

        let id: String
        let status: String
        let createdAt: String
        let billedAt: String?
        let currencyCode: String
        let details: Details

        func order() throws -> Order {
            guard status == "completed" || status == "paid",
                  let original = Int(details.totals.grandTotal),
                  let adjusted = Int(details.adjustedTotals.grandTotal),
                  original >= 0, adjusted >= 0, adjusted <= original
            else { throw malformedBillingData }
            return try BillingOrder(
                provider: .paddle, id: id, timestamp: billedAt ?? createdAt,
                product: details.lineItems.first?.product?.name,
                currency: currencyCode, total: original, refund: original - adjusted,
                status: original > 0 && adjusted == 0 ? .refunded : .paid, email: nil, name: nil
            ).normalized()
        }
    }

    let data: [Transaction]
    let meta: Meta
}

private struct PolarPage: Decodable {
    struct Pagination: Decodable { let maxPage: Int }

    struct Purchase: Decodable {
        struct Customer: Decodable {
            let email: String?
            let name: String?
        }

        struct Product: Decodable { let name: String }
        struct Line: Decodable { let label: String }

        let id: String
        let status: String
        let createdAt: String
        let currency: String
        let totalAmount: Int
        let refundedAmount: Int
        let refundedTaxAmount: Int
        let customer: Customer?
        let product: Product?
        let items: [Line]?

        func order() throws -> Order {
            let state: OrderStatus = switch status {
            case "paid", "partially_refunded": .paid
            case "refunded": .refunded
            case "pending": .pending
            case "void": .failed
            default: .unknown
            }
            guard refundedAmount >= 0, refundedTaxAmount >= 0,
                  refundedAmount <= totalAmount, refundedTaxAmount <= totalAmount - refundedAmount
            else { throw malformedBillingData }
            return try BillingOrder(
                provider: .polar, id: id, timestamp: createdAt,
                product: product?.name ?? items?.first?.label,
                currency: currency, total: totalAmount, refund: refundedAmount + refundedTaxAmount,
                status: state, email: customer?.email, name: customer?.name
            ).normalized()
        }
    }

    let items: [Purchase]
    let pagination: Pagination
}

private var malformedBillingData: SalesAPIError {
    .decodingError(underlying: CocoaError(.coderReadCorrupt))
}

private struct BillingOrder {
    let provider: SalesProviderType
    let id: String
    let timestamp: String
    let product: String?
    let currency: String
    let total: Int
    let refund: Int
    let status: OrderStatus
    let email: String?
    let name: String?

    func normalized() throws -> Order {
        let code = currency.uppercased()
        let scale = ["CLP", "JPY", "KRW"].contains(code) ? 100 : 1
        guard !id.isEmpty, code.count == 3, total <= Int.max / scale,
              let created = (try? Date(timestamp, strategy: .iso8601))
                  ?? (try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        else { throw malformedBillingData }

        return Order(
            id: "\(provider.rawValue)_\(id)", orderNumber: nil, status: status, total: total * scale,
            subtotal: nil, tax: nil, discountTotal: nil, currency: code,
            customerEmail: email ?? "", customerName: name ?? "",
            productName: product ?? provider.displayName, variantName: nil, createdAt: created,
            refundedAt: nil, refundedAmount: refund * scale, provider: provider,
            totalFormatted: nil, subtotalFormatted: nil, taxFormatted: nil, discountTotalFormatted: nil,
            taxName: nil, taxRate: nil, taxInclusive: nil, receiptURL: nil, identifier: id,
            gumroadSaleID: nil, ipCountry: nil, stripePaymentIntentID: nil, paymentMethod: nil
        )
    }
}
