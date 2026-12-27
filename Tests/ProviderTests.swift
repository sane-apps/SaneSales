import Foundation
import SwiftUI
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

    @Test("Stripe: yen-type and dinar amounts become hundredths; special cases stay as sent")
    func stripeMinorUnits() {
        #expect(StripeAmount.hundredths(1099, currency: "usd") == 1099)
        #expect(StripeAmount.hundredths(500, currency: "jpy") == 50000)
        #expect(StripeAmount.hundredths(19000, currency: "KRW") == 1_900_000)
        #expect(StripeAmount.hundredths(5120, currency: "kwd") == 512)
        for code in ["isk", "huf", "twd", "ugx"] {
            #expect(StripeAmount.hundredths(500, currency: code) == 500)
        }
    }

    @Test("Stripe: a yen charge, its refund and the balance all read in whole yen")
    func stripeYenCharge() async throws {
        let mockSessionID = UUID().uuidString
        let session = makeMockSession(sessionID: mockSessionID)
        defer { MockURLProtocol.removeHandler(sessionID: mockSessionID) }

        MockURLProtocol.withHandler(sessionID: mockSessionID) { request in
            let url = try #require(request.url)
            switch url.path {
            case "/v1/charges":
                return try makeJSONResponse(url: url, json: """
                {
                  "data": [{
                    "id": "ch_jpy", "amount": 5000, "amount_refunded": 1000, "currency": "jpy",
                    "created": 1700000000, "customer": null, "description": "Yen", "paid": true,
                    "refunded": false, "status": "succeeded", "receipt_url": null, "payment_intent": "pi_1",
                    "billing_details": { "email": null, "name": null, "phone": null, "address": null },
                    "payment_method_details": null
                  }],
                  "has_more": false
                }
                """)
            case "/v1/account":
                return try makeJSONResponse(url: url, json: """
                {
                  "id": "acct_jp", "email": null, "country": "JP", "default_currency": "jpy",
                  "charges_enabled": true, "business_profile": null, "created": 1700000000
                }
                """)
            default:
                return try makeJSONResponse(url: url, json: """
                { "available": [{ "amount": 100, "currency": "jpy" }], "pending": [{ "amount": 200, "currency": "jpy" }] }
                """)
            }
        }

        let provider = StripeProvider(apiKey: "sk_test_123", session: session)
        let order = try #require(try await provider.fetchAllOrders().first)
        #expect(order.total == 500_000)
        #expect(order.netTotal == 400_000)
        #expect(try await provider.fetchStore().totalRevenue == 30000)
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

// MARK: - Bugs customers already met once

/// Answers all three stores: `key` when a key is checked, `sales` for everything else.
/// The reply is a valid, empty shop for each of them, so a first load works unless `sales` says otherwise.
private func serveStores(sessionID: String, key: Int, sales: Int = 200) {
    MockURLProtocol.withHandler(sessionID: sessionID) { request in
        guard let url = request.url else { throw URLError(.badURL) }
        let checksKey = ["/v1/stores", "/v2/user", "/v1/account"].contains(url.path)
        let lemonSqueezyStore = #"{ "id": "1", "attributes": { "name": "Test", "currency": "USD" } }"#
        let body = """
        {
          "data": [\(url.path == "/v1/stores" ? lemonSqueezyStore : "")], "meta": { "page": { "lastPage": 1 } },
          "success": true, "user": { "user_id": "u1", "name": "Test" }, "sales": [], "products": [],
          "id": "acct_1", "default_currency": "usd", "charges_enabled": true, "has_more": false,
          "available": [], "pending": []
        }
        """
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: checksKey ? key : sales, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        ))
        return (response, Data(body.utf8))
    }
}

#if os(macOS)
    @MainActor
    private final class Icons {
        var dock = true
        var menuBar = true
    }
#endif

@Suite("Past customer bugs stay fixed", .serialized)
@MainActor
struct PastCustomerBugTests {
    private func keyName(_ store: SalesProviderType) -> String {
        switch store {
        case .lemonSqueezy: KeychainService.lemonSqueezyAPIKey
        case .gumroad: KeychainService.gumroadAPIKey
        case .stripe: KeychainService.stripeAPIKey
        }
    }

    /// Keys stay in memory and every request is answered here, never by a real store.
    private func proManager() throws -> SalesManager {
        try #require(SalesStorage.isIsolated)
        let manager = SalesManager()
        manager.resetForUITests()
        manager.updateProAccess(isPaidPro: true)
        return manager
    }

    private func connect(
        _ store: SalesProviderType, key: String, to manager: SalesManager, session: URLSession
    ) async -> Bool {
        switch store {
        case .lemonSqueezy: await manager.setLemonSqueezyAPIKey(key, session: session)
        case .gumroad: await manager.setGumroadAPIKey(key, session: session)
        case .stripe: await manager.setStripeAPIKey(key, session: session)
        }
    }

    // Other suites share the in-memory keys, so each saved key is read right after
    // `connect` returns, before the main actor can run anything else.

    @Test("A key the store rejects is called invalid, and a store that is down is not")
    func rejectedKeySaysSo() async throws {
        for store in SalesProviderType.allCases {
            for status in [401, 500] {
                let sessionID = UUID().uuidString
                serveStores(sessionID: sessionID, key: status)
                defer { MockURLProtocol.removeHandler(sessionID: sessionID) }
                let manager = try proManager()
                defer { manager.resetForUITests() }

                let connected = await connect(store, key: "test_key", to: manager, session: makeMockSession(sessionID: sessionID))
                let saved = KeychainService.exists(account: keyName(store))
                #expect(!connected)
                #expect(!saved)
                switch manager.error {
                case .invalidAPIKey? where status == 401: break
                case .serverError(statusCode: 500)? where status == 500: break
                default: Issue.record("\(store) answered \(status), but the app reports \(String(describing: manager.error))")
                }
            }
        }
    }

    @Test("A key pasted with spaces or a line break is saved clean")
    func pastedKeyIsCleaned() async throws {
        for store in SalesProviderType.allCases {
            let sessionID = UUID().uuidString
            serveStores(sessionID: sessionID, key: 200)
            defer { MockURLProtocol.removeHandler(sessionID: sessionID) }
            let manager = try proManager()
            defer { manager.resetForUITests() }

            let connected = await connect(store, key: "  test_key \n", to: manager, session: makeMockSession(sessionID: sessionID))
            let saved = KeychainService.loadString(account: keyName(store))
            #expect(connected)
            #expect(saved == "test_key")
        }
    }

    @Test("A good key stays connected when the first load of sales fails")
    func goodKeySurvivesFailedFirstLoad() async throws {
        for store in SalesProviderType.allCases {
            let sessionID = UUID().uuidString
            serveStores(sessionID: sessionID, key: 200, sales: 500)
            defer { MockURLProtocol.removeHandler(sessionID: sessionID) }
            let manager = try proManager()
            defer { manager.resetForUITests() }

            let connected = await connect(store, key: "test_key", to: manager, session: makeMockSession(sessionID: sessionID))
            let saved = KeychainService.exists(account: keyName(store))
            #expect(connected)
            #expect(saved)
            for _ in 0 ..< 500 where manager.error == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(manager.error != nil)
            #expect(manager.connectedProviders == [store])
        }
    }

    #if os(macOS)
        @Test("Hiding the last icon brings the other one back")
        func oneIconAlwaysStays() {
            for hidesDockFirst in [true, false] {
                let icons = Icons()
                let dock = Binding(get: { icons.dock }, set: { icons.dock = $0 })
                let menuBar = Binding(get: { icons.menuBar }, set: { icons.menuBar = $0 })
                let dockSwitch = SaneSalesIconSwitch.binding(dock, other: menuBar)
                let menuBarSwitch = SaneSalesIconSwitch.binding(menuBar, other: dock)
                (hidesDockFirst ? dockSwitch : menuBarSwitch).wrappedValue = false
                #expect(icons.dock != hidesDockFirst)
                #expect(icons.menuBar == hidesDockFirst)
                (hidesDockFirst ? menuBarSwitch : dockSwitch).wrappedValue = false
                #expect(icons.dock == hidesDockFirst)
                #expect(icons.menuBar != hidesDockFirst)
            }
        }
    #endif
}
