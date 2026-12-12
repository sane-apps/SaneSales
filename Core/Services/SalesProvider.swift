import Foundation

protocol OrderProvider: Sendable {
    var providerType: SalesProviderType { get }
    func fetchAllOrders() async throws -> [Order]
    func validateAPIKey(_ key: String) async throws -> Bool
}

protocol SalesProvider: OrderProvider {
    func fetchOrders(page: Int, pageSize: Int) async throws -> OrdersPage
    func fetchProducts() async throws -> [Product]
    func fetchStore() async throws -> Store
}

struct OrdersPage: Sendable {
    let orders: [Order]
    let currentPage: Int
    let lastPage: Int
    let hasMore: Bool
}

enum SalesAPIError: Error, LocalizedError {
    case invalidAPIKey
    case rateLimited
    case networkError(underlying: Error)
    case decodingError(underlying: Error)
    case serverError(statusCode: Int)
    case noAPIKey
    case proRequired(feature: String)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            "Invalid API key. Check your key in Settings."
        case .rateLimited:
            "Rate limited. Try again in a moment."
        case let .networkError(error):
            "Network error: \(error.localizedDescription)"
        case .decodingError:
            "Failed to parse response from server."
        case let .serverError(code):
            "Server error (\(code)). Try again later."
        case .noAPIKey:
            "No API key configured. Add one in Settings."
        case let .proRequired(feature):
            "Pro required: \(feature)"
        }
    }
}
