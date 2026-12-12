import Foundation

struct LemonHistory: Sendable {
    let file: URL

    init(directory: URL = .applicationSupportDirectory) {
        file = directory.appending(path: "SaneSales/LemonHistory.json")
    }

    private static let cutoff = ISO8601DateFormatter().date(from: "2027-04-01T00:00:00Z")!
    static func isReadOnly(at date: Date = Date()) -> Bool {
        date >= cutoff
    }

    func read() throws -> [Order] {
        do {
            return try JSONDecoder().decode([Order].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func save(_ orders: [Order]) throws {
        try LocalSalesFile.save(orders, to: file)
    }

    static func merge(saved: [Order], live: [Order]) -> [Order] {
        var byID = [String: Order]()
        for order in saved where order.provider == .lemonSqueezy { byID[order.id] = order }
        for order in live where order.provider == .lemonSqueezy { byID[order.id] = order }
        return (live.filter { $0.provider != .lemonSqueezy } + Array(byID.values))
            .sorted { $0.createdAt > $1.createdAt }
    }
}

enum LocalSalesFile {
    static func save(_ value: some Encodable, to file: URL) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtection])
    }
}
