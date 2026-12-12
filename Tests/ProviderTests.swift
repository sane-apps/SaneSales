import Foundation
import Testing

@testable import SaneSales

struct ProviderTests {
    @Test("Stripe: partial refunds reduce netTotal")
    func stripePartialRefunds() async throws {
        let mockSessionID = UUID().uuidString
        let session = makeMockSession(sessionID: mockSessionID)
        defer { MockURLProtocol.removeHandler(sessionID: mockSessionID) }

        MockURLProtocol.withHandler(sessionID: mockSessionID) { request in
            guard let url = request.url else {
                throw URLError(.badURL)
            }

            switch url.path {
            case "/v1/charges":
                return try makeJSONResponse(
                    url: url,
                    json: """
                    {
                      "data": [
                        {
                          "id": "ch_1",
                          "amount": 1000,
                          "amount_refunded": 250,
                          "currency": "usd",
                          "created": 1700000000,
                          "customer": null,
                          "description": "Test Charge",
                          "paid": true,
                          "refunded": false,
                          "status": "succeeded",
                          "receipt_url": "https://example.com/receipt",
                          "payment_intent": "pi_1",
                          "billing_details": { "email": "buyer@example.com", "name": "Buyer", "phone": null, "address": null },
                          "payment_method_details": {
                            "card": { "brand": "visa", "last4": "4242", "exp_month": 12, "exp_year": 2030 }
                          }
                        }
                      ],
                      "has_more": false
                    }
                    """
                )
            case "/v1/products":
                return try makeJSONResponse(
                    url: url,
                    json: """
                    { "data": [], "has_more": false }
                    """
                )
            case "/v1/account":
                return try makeJSONResponse(
                    url: url,
                    json: """
                    {
                      "id": "acct_123",
                      "email": "owner@example.com",
                      "country": "US",
                      "default_currency": "usd",
                      "charges_enabled": true,
                      "business_profile": { "name": "Test", "url": "https://example.com" },
                      "created": 1700000000
                    }
                    """
                )
            case "/v1/balance":
                return try makeJSONResponse(
                    url: url,
                    json: """
                    {
                      "available": [{ "amount": 100, "currency": "usd" }],
                      "pending": [{ "amount": 200, "currency": "usd" }]
                    }
                    """
                )
            default:
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
        }

        let provider = StripeProvider(apiKey: "sk_test_123", session: session)
        let orders = try await provider.fetchAllOrders()

        #expect(orders.count == 1)
        #expect(orders[0].status == .paid)
        #expect(orders[0].total == 1000)
        #expect(orders[0].refundedAmount == 250)
        #expect(orders[0].netTotal == 750)
    }

    @Test("Lemon Squeezy: partial_refund orders count as revenue minus the refund")
    func lemonSqueezyPartialRefundCountsNetRevenue() async throws {
        let mockSessionID = UUID().uuidString
        let session = makeMockSession(sessionID: mockSessionID)
        defer { MockURLProtocol.removeHandler(sessionID: mockSessionID) }

        MockURLProtocol.withHandler(sessionID: mockSessionID) { request in
            guard let url = request.url else {
                throw URLError(.badURL)
            }
            guard url.path == "/v1/orders" else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            return try makeJSONResponse(
                url: url,
                json: """
                {
                  "data": [
                    {
                      "id": "1",
                      "type": "orders",
                      "attributes": {
                        "status": "partial_refund",
                        "total": 5000,
                        "currency": "USD",
                        "user_email": "buyer@example.com",
                        "user_name": "Buyer",
                        "refunded": false,
                        "refunded_at": null,
                        "refunded_amount": 2000,
                        "first_order_item": { "product_name": "Widget", "variant_name": null },
                        "created_at": "2026-01-15T10:30:00Z"
                      }
                    },
                    {
                      "id": "2",
                      "type": "orders",
                      "attributes": {
                        "status": "paid",
                        "total": 1000,
                        "currency": "USD",
                        "user_email": "other@example.com",
                        "user_name": "Other",
                        "refunded": false,
                        "refunded_at": null,
                        "refunded_amount": 0,
                        "first_order_item": { "product_name": "Widget", "variant_name": null },
                        "created_at": "2026-01-16T10:30:00Z"
                      }
                    },
                    {
                      "id": "3",
                      "type": "orders",
                      "attributes": {
                        "status": "refunded",
                        "total": 700,
                        "currency": "USD",
                        "user_email": "third@example.com",
                        "user_name": "Third",
                        "refunded": true,
                        "refunded_at": "2026-01-18T10:30:00Z",
                        "refunded_amount": 700,
                        "first_order_item": { "product_name": "Widget", "variant_name": null },
                        "created_at": "2026-01-17T10:30:00Z"
                      }
                    }
                  ],
                  "meta": { "page": { "lastPage": 1 } }
                }
                """
            )
        }

        let provider = LemonSqueezyProvider(apiKey: "ls_test_123", session: session)
        let orders = try await provider.fetchAllOrders()

        #expect(orders.count == 3)
        let partial = try #require(orders.first { $0.id == "1" })
        #expect(partial.status == .paid)
        #expect(partial.isRefunded)
        #expect(partial.refundedAmount == 2000)
        #expect(partial.netTotal == 3000)
        #expect(orders.first { $0.id == "3" }?.status == .refunded)

        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.allTimeRevenue == 4000) // 5000 - 2000 refunded, plus 1000; the full refund counts 0
        #expect(metrics.allTimeOrders == 2)
        #expect(metrics.productBreakdown.first?.revenue == 4000)
    }

    @Test("Lemon Squeezy status mapping keeps other statuses")
    func lemonSqueezyStatusMapping() {
        #expect(OrderStatus.lemonSqueezy("partial_refund") == .paid)
        #expect(OrderStatus.lemonSqueezy("paid") == .paid)
        #expect(OrderStatus.lemonSqueezy("refunded") == .refunded)
        #expect(OrderStatus.lemonSqueezy("pending") == .pending)
        #expect(OrderStatus.lemonSqueezy("failed") == .failed)
        #expect(OrderStatus.lemonSqueezy("fraudulent") == .unknown)
    }

    @Test("Gumroad: follows next_page_url pagination")
    func gumroadPagination() async throws {
        let mockSessionID = UUID().uuidString
        let session = makeMockSession(sessionID: mockSessionID)
        let requests = RequestRecorder()
        defer { MockURLProtocol.removeHandler(sessionID: mockSessionID) }

        MockURLProtocol.withHandler(sessionID: mockSessionID) { request in
            requests.record(request)

            guard let url = request.url else {
                throw URLError(.badURL)
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let hasAccessToken = query.contains(where: { $0.name == "access_token" })
            #expect(hasAccessToken)

            switch url.path {
            case "/v2/sales":
                let hasPageKey = query.contains(where: { $0.name == "page_key" })
                if hasPageKey {
                    return try makeJSONResponse(
                        url: url,
                        json: """
                        {
                          "success": true,
                          "sales": [
                            {
                              "id": "sale_2",
                              "email": "buyer2@example.com",
                              "full_name": "Buyer Two",
                              "product_name": "Second Product",
                              "variant_name": null,
                              "price": 500,
                              "currency": "USD",
                              "refunded": false,
                              "formatted_display_price": "$5",
                              "order_id": "ord_2",
                              "ip_country": "US",
                              "created_at": "2026-01-16T10:30:00Z"
                            }
                          ],
                          "next_page_url": null
                        }
                        """
                    )
                } else {
                    return try makeJSONResponse(
                        url: url,
                        json: """
                        {
                          "success": true,
                          "sales": [
                            {
                              "id": "sale_1",
                              "email": "buyer1@example.com",
                              "full_name": "Buyer One",
                              "product_name": "First Product",
                              "variant_name": null,
                              "price": 1000,
                              "currency": "USD",
                              "refunded": false,
                              "formatted_display_price": "$10",
                              "order_id": "ord_1",
                              "ip_country": "US",
                              "created_at": "2026-01-15T10:30:00.123Z"
                            }
                          ],
                          "next_page_url": "https://api.gumroad.com/v2/sales?page_key=abc"
                        }
                        """
                    )
                }
            case "/v2/products":
                return try makeJSONResponse(
                    url: url,
                    json: """
                    { "success": true, "products": [] }
                    """
                )
            case "/v2/user":
                return try makeJSONResponse(
                    url: url,
                    json: """
                    { "success": true, "user": { "user_id": "u1", "name": "Test", "display_name": "Test", "url": "https://gumroad.com/test", "profile_url": null } }
                    """
                )
            default:
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
        }

        let provider = GumroadProvider(apiKey: "gr_test_123", session: session)
        let orders = try await provider.fetchAllOrders()

        #expect(orders.count == 2)
        #expect(Set(orders.map(\.id)) == Set(["sale_1", "sale_2"]))

        let recorded = requests.snapshot()
        #expect(recorded.count >= 2)
    }
}

// MARK: - Mock URL loading

private final class MockURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    private final class HandlerStore {
        let lock = NSLock()
        var handlers: [String: Handler] = [:]
    }

    private static let store = HandlerStore()

    static func withHandler(sessionID: String, _ handler: @escaping Handler) {
        store.lock.lock()
        store.handlers[sessionID] = handler
        store.lock.unlock()
    }

    static func removeHandler(sessionID: String) {
        store.lock.lock()
        store.handlers.removeValue(forKey: sessionID)
        store.lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let client else { return }

        let sessionID = request.value(forHTTPHeaderField: "X-Mock-Session") ?? ""
        let handler: Handler?

        Self.store.lock.lock()
        handler = Self.store.handlers[sessionID]
        Self.store.lock.unlock()

        guard let handler else {
            client.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        do {
            let (response, data) = try handler(request)
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: data)
            client.urlProtocolDidFinishLoading(self)
        } catch {
            client.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockSession(sessionID: String) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    config.httpAdditionalHeaders = ["X-Mock-Session": sessionID]
    return URLSession(configuration: config)
}

private func makeJSONResponse(url: URL, json: String) throws -> (HTTPURLResponse, Data) {
    let data = try #require(json.data(using: .utf8))
    let response = try #require(HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
    ))
    return (response, data)
}

private final class RequestRecorder {
    private var requests: [URLRequest] = []
    private let lock = NSLock()

    func record(_ request: URLRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        let copy = requests
        lock.unlock()
        return copy
    }
}

struct SalesMigrationTests {
    @Test("Stripe keeps no-charge managed checkouts and counts a paid charge only once")
    func managedSessions() async throws {
        let id = UUID().uuidString
        let session = makeMockSession(sessionID: id)
        defer { MockURLProtocol.removeHandler(sessionID: id) }
        let charge = """
        {"id":"ch_1","amount":900,"amount_refunded":100,"created":1234,"currency":"usd",
         "paid":true,"refunded":false,"status":"succeeded","payment_intent":"pi_1"}
        """
        MockURLProtocol.withHandler(sessionID: id) { request in
            let url = try #require(request.url)
            if url.path == "/v1/charges" {
                return try makeJSONResponse(url: url, json: """
                {"data":[\(charge)],"has_more":false}
                """)
            }
            #expect(url.path == "/v1/checkout/sessions")
            return try makeJSONResponse(url: url, json: """
            {"data":[
              {"id":"a","created":1234,"amount_total":900,"payment_status":"paid",
               "managed_payments":{"enabled":true},"payment_intent":{"latest_charge":\(charge)}},
              {"id":"b","created":1235,"amount_total":0,"currency":"usd","payment_status":"paid",
               "managed_payments":{"enabled":true},"payment_intent":null},
              {"id":"c","created":1236,"amount_total":0,"currency":"usd","payment_status":"unpaid",
               "managed_payments":{"enabled":true},"payment_intent":null}
            ],"has_more":false}
            """)
        }
        let orders = try await StripeProvider(apiKey: "fixture", session: session).fetchAllOrders()
        #expect(orders.map(\.id) == ["b", "ch_1"])
        #expect(SalesMetrics.compute(from: orders).allTimeRevenue == 800)
    }

    @Test("A complete import survives restart, retry, a failed page and another provider's refresh")
    @MainActor
    func history() async throws {
        let id = UUID().uuidString
        let session = makeMockSession(sessionID: id)
        defer { MockURLProtocol.removeHandler(sessionID: id) }
        let archive = LemonHistory(directory: FileManager.default.temporaryDirectory.appending(path: id))
        let cache = CacheService(defaults: UserDefaults(suiteName: id)!)
        let manager = SalesManager(archive: archive, cache: cache, now: { Date(timeIntervalSince1970: 0) })
        manager.updateProAccess(isPaidPro: true)
        manager.lemonSqueezyProvider = LemonSqueezyProvider(apiKey: "fixture", session: session)
        MockURLProtocol.withHandler(sessionID: id) { request in
            let url = try #require(request.url)
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "page[number]" }?.value
            let number = try #require(page)
            return try makeJSONResponse(url: url, json: """
            {"data":[{"id":"\(number)","attributes":{"status":"paid","total":799,"currency":"USD",
            "created_at":"2026-12-0\(number)T01:00:00Z"}}],"meta":{"page":{"last_page":2}}}
            """)
        }
        await manager.importLemonHistory()
        await manager.importLemonHistory()
        #expect(manager.historyCount == 2)
        #expect(manager.orders.map(\.id) == ["2", "1"])
        MockURLProtocol.withHandler(sessionID: id) { request in
            let url = try #require(request.url)
            if url.absoluteString.contains("=2&") { throw URLError(.notConnectedToInternet) }
            return try makeJSONResponse(url: url, json: """
            {"data":[{"id":"3","attributes":{"status":"paid","total":900,"currency":"USD",
            "created_at":"2026-12-03T01:00:00Z"}}],"meta":{"page":{"last_page":2}}}
            """)
        }
        await manager.importLemonHistory()
        await cache.clearCache()
        let restarted = SalesManager(archive: archive, cache: cache, now: { .distantFuture })
        #expect(restarted.historyCount == 2)
        restarted.updateProAccess(isPaidPro: true)
        restarted.lemonSqueezyProvider = manager.lemonSqueezyProvider
        restarted.gumroadProvider = nil
        restarted.stripeProvider = nil
        restarted.billingProviders = [:]
        await restarted.refresh()
        #expect(restarted.error == nil)
        #expect(restarted.orders.map(\.id) == ["2", "1"])
        #expect(restarted.metrics.allTimeRevenue == 1598)
        let stripe = try #require(DemoData.allOrders.first { $0.provider == .stripe })
        let merged = LemonHistory.merge(saved: try archive.read(), live: [stripe])
        #expect(merged.count == 3)
        #expect(merged.filter { $0.provider == .lemonSqueezy }.map(\.id) == ["2", "1"])
        restarted.forgetLemonHistory()
        #expect(try archive.read().isEmpty)
    }

    @Test("March 31 is the final live day")
    func cutoff() throws {
        #expect(!LemonHistory.isReadOnly(at: try Date("2027-03-31T23:59:59Z", strategy: .iso8601)))
        #expect(LemonHistory.isReadOnly(at: try Date("2027-04-01T00:00:00Z", strategy: .iso8601)))
    }

    @Test("License Kit joins Stripe charges and prices without adding revenue, and rejects duplicate imports")
    func licenseKit() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = LicenseKitSource(directory: folder)
        let url = folder.appending(path: "sales.json")
        let fixture = """
        {
          "orders": [
            {
              "id": "43",
              "number": 43,
              "payment_intent": "pi_fixture_sanelot_43",
              "product": "sanelot",
              "amount_total": 999,
              "currency": "usd",
              "refunded_at": "2026-12-12T02:00:00.000Z",
              "created_at": "2026-12-12T01:00:00.000Z",
              "activations": 0,
              "charge_id": "ch_fixture_sanelot_43",
              "product_id": "prod_fixture_sanelot",
              "price_id": "price_fixture_sanelot_999"
            },
            {
              "id": "42",
              "number": 42,
              "payment_intent": "pi_fixture_sanelot_42",
              "product": "sanelot",
              "amount_total": 999,
              "currency": "usd",
              "refunded_at": null,
              "created_at": "2026-12-12T00:00:00.000Z",
              "activations": 1,
              "charge_id": "ch_fixture_sanelot_42",
              "product_id": "prod_fixture_sanelot",
              "price_id": "price_fixture_sanelot_999"
            }
          ],
          "activations": 5,
          "next": null
        }
        """
        try Data(fixture.utf8).write(to: url)
        _ = try await source.replace(from: url)
        _ = try await source.replace(from: url)
        let result = try #require(try LicenseKitSource(directory: folder).load())
        #expect(result.activations == 5)
        #expect(result.orders.map(\.id) == ["43", "42"])
        #expect(result.orders.first?.refundedAt != nil)
        let active = try #require(result.orders.last)
        #expect(active.activations == 1)
        #expect(active.displayTotal?.contains("9.99") == true)
        let stripe = """
        {"id":"ch_fixture_sanelot_42","status":"paid","total":999,"currency":"USD",
         "customerEmail":"","customerName":"","productName":"Stripe","createdAt":1,"provider":"stripe"}
        """
        let product = """
        {"id":"prod_fixture_sanelot","name":"SaneLot","price":999,"currency":"USD",
         "status":"active","createdAt":1,"provider":"stripe","stripeDefaultPrice":"price_fixture_sanelot_999"}
        """
        let orders = [try JSONDecoder().decode(Order.self, from: Data(stripe.utf8))]
        let catalog = [try JSONDecoder().decode(Product.self, from: Data(product.utf8))]
        let index = StripeIndex(orders: orders, catalog: catalog)
        #expect(index.order(for: active)?.netTotal == 999)
        #expect(index.name(for: active) == "SaneLot")
        #expect(index.order(for: result.orders[0]) == nil)
        try Data(fixture.replacingOccurrences(of: "\"43\"", with: "\"42\"").utf8).write(to: url)
        await #expect(throws: CocoaError.self) { try await source.replace(from: url) }
        #expect(try source.load()?.orders.count == 2)
    }
}
