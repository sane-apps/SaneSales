import Foundation
import Testing

@testable import SaneSales

struct BillingProviderTests {
    @Test("Paddle follows the transaction cursor on the original host and deducts adjustments")
    func paddlePages() async throws {
        let provider = BillingProvider(providerType: .paddle, apiKey: "fixture") { request in
            let url = try #require(request.url)
            #expect(url.scheme == "https")
            #expect(url.host == "api.paddle.com")
            #expect(url.path == "/transactions")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "status", value: "paid,completed")))
            #expect(query.contains(URLQueryItem(name: "per_page", value: "30")))
            let after = query.first { $0.name == "after" }?.value
            if let after { #expect(after == "txn_a") }
            let first = after == nil
            return try billingResponse(url, """
                {
                  "data": [{
                    "id": "\(first ? "txn_a" : "txn_b")", "status": "completed",
                    "currency_code": "USD", "created_at": "2025-01-02T01:02:03Z",
                    "details": {
                      "totals": {"grand_total": "1000"},
                      "adjusted_totals": {"grand_total": "\(first ? "755" : "0")"},
                      "line_items": [{"product": {"name": "Editor"}}]
                    }
                  }],
                  "meta": {"pagination": {"has_more": \(first), "next": "https://example.org/leak"}}
                }
                """)
        }
        let orders = try await provider.fetchAllOrders()
        #expect(orders.map(\.status) == [.paid, .refunded])
        #expect(orders.map(\.netTotal) == [755, 0])
        #expect(orders.first?.productName == "Editor")
        #expect(SalesMetrics.compute(from: orders).allTimeRevenue == 755)
    }

    @Test("Polar joins numbered pages, counts refunded tax once, and excludes pending orders")
    func polarPages() async throws {
        let provider = BillingProvider(providerType: .polar, apiKey: "fixture") { request in
            let url = try #require(request.url)
            #expect(url.host == "api.polar.sh")
            #expect(url.absoluteString.hasPrefix("https://api.polar.sh/v1/orders/?"))
            #expect(request.httpMethod == "GET")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = try #require(query.first { $0.name == "page" }?.value)
            #expect(["1", "2"].contains(page))
            let paid = page == "1"
            return try billingResponse(url, """
                {
                  "items": [{
                    "id": "id-\(page)", "status": "\(paid ? "partially_refunded" : "pending")",
                    "currency": "usd", "created_at": "2025-01-02T01:02:03.123456Z",
                    "total_amount": 1100, "refunded_amount": \(paid ? 200 : 0),
                    "refunded_tax_amount": \(paid ? 20 : 0),
                    "customer": {"email": "user@example.com"}, "items": [{"label": "Monthly"}]
                  }],
                  "pagination": {"max_page": 2}
                }
                """)
        }
        let orders = try await provider.fetchAllOrders()
        #expect(orders.map(\.currency) == ["USD", "USD"])
        #expect(orders.first?.productName == "Monthly")
        #expect(orders.first?.customerEmail == "user@example.com")
        #expect(orders.first?.refundedAmount == 220)
        #expect(SalesMetrics.compute(from: orders).allTimeRevenue == 880)
    }

    @Test("Paddle rejects a non-advancing cursor instead of returning a truncated import")
    func invalidCursor() async throws {
        let provider = BillingProvider(providerType: .paddle, apiKey: "fixture") { request in
            try billingResponse(#require(request.url), """
                {"data": [], "meta": {"pagination": {"has_more": true}}}
                """)
        }
        await #expect(throws: SalesAPIError.self) { try await provider.fetchAllOrders() }
    }

    @Test("A rejected read token cannot connect", arguments: [SalesProviderType.paddle, .polar])
    func rejectedKey(type: SalesProviderType) async throws {
        let provider = BillingProvider(providerType: type, apiKey: "old") { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer candidate")
            return try billingResponse(#require(request.url), "{}", status: 403)
        }
        let valid = try await provider.validateAPIKey("candidate")
        #expect(!valid)
    }
}

private func billingResponse(_ url: URL, _ body: String, status: Int = 200) throws -> (Data, URLResponse) {
    let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
}
