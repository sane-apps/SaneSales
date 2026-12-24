import WidgetKit

struct SalesWidgetProvider: TimelineProvider {
    func placeholder(in _: Context) -> SalesWidgetEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (SalesWidgetEntry) -> Void) {
        let cached = loadCachedEntry(at: Date())
        let entry = context.isPreview ? (cached ?? .placeholder) : (cached ?? .empty)
        completion(entry)
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<SalesWidgetEntry>) -> Void) {
        let now = Date()
        var entries = [loadCachedEntry(at: now) ?? .empty]
        // "Today" starts again at midnight even if the system delays the next refresh.
        if let midnight = Calendar.current.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0),
            matchingPolicy: .nextTime
        ) {
            entries.append(loadCachedEntry(at: midnight) ?? .empty)
        }
        // Refresh every 30 minutes
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 30, to: now)!
        let timeline = Timeline(entries: entries, policy: .after(nextUpdate))
        completion(timeline)
    }

    private func loadCachedEntry(at date: Date) -> SalesWidgetEntry? {
        let defaults = SharedStore.userDefaults()
        guard SharedStore.isProEnabled(defaults: defaults) else {
            return .locked
        }
        guard let snapshot = SharedStore.loadSalesSnapshot(defaults: defaults)?.asOf(date) else { return nil }
        return SalesWidgetEntry(
            date: date,
            todayRevenue: snapshot.todayRevenue,
            todayOrders: snapshot.todayOrders,
            monthRevenue: snapshot.monthRevenue,
            currency: snapshot.currency
        )
    }
}
