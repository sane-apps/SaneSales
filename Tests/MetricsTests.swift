import Foundation
@testable import SaneSales
import Testing

struct MetricsTests {
    // MARK: - Helpers

    private func makeOrder(
        id: String = UUID().uuidString,
        total: Int = 500,
        status: OrderStatus = .paid,
        productName: String = "TestProduct",
        date: Date = Date(),
        refundedAmount: Int? = nil,
        provider: SalesProviderType = .lemonSqueezy,
        currency: String = "USD"
    ) -> Order {
        Order(
            id: id,
            orderNumber: nil,
            status: status,
            total: total,
            subtotal: nil,
            tax: nil,
            discountTotal: nil,
            currency: currency,
            customerEmail: "test@example.com",
            customerName: "Test User",
            productName: productName,
            variantName: nil,
            createdAt: date,
            refundedAt: nil,
            refundedAmount: refundedAmount,
            provider: provider,
            totalFormatted: nil,
            subtotalFormatted: nil,
            taxFormatted: nil,
            discountTotalFormatted: nil,
            taxName: nil,
            taxRate: nil,
            taxInclusive: nil,
            receiptURL: nil,
            identifier: nil,
            gumroadSaleID: nil,
            ipCountry: nil,
            stripePaymentIntentID: nil,
            paymentMethod: nil
        )
    }

    // MARK: - Tests

    @Test("Chart axis policy keeps long ranges readable and large values compact")
    func chartAxisPolicyKeepsLongRangesReadableAndLargeValuesCompact() {
        #expect(SaneSalesChartAxisPolicy.xAxisStride(for: 7) == 1)
        #expect(SaneSalesChartAxisPolicy.xAxisStride(for: 30) == 7)
        #expect(SaneSalesChartAxisPolicy.xAxisStride(for: 90) == 14)
        #expect(SaneSalesChartAxisPolicy.xAxisStride(for: 180) == 30)

        #expect(SaneSalesChartAxisPolicy.yAxisUpperBound(for: 3_000) > 3_000)
        // No sales: the axis still reads $0, $1, $2, never the same label twice.
        #expect(SaneSalesChartAxisPolicy.yAxisUpperBound(for: 0) == 2)
        // The top line hugs the tallest bar: $33 reads $0, $20, $40, not a blank strip up to $50.
        #expect(SaneSalesChartAxisPolicy.yAxisUpperBound(for: 33) == 40)
        #expect(SaneSalesChartAxisPolicy.yAxisValues(upTo: 40) == [0, 20, 40])
        #expect(SaneSalesChartAxisPolicy.yAxisUpperBound(for: 200) == 240)
        #expect(SaneSalesChartAxisPolicy.yAxisUpperBound(for: 1_000) == 1_200)
        for cents in stride(from: 1, through: 5_000_000, by: 4_999) {
            let revenue = Decimal(cents) / 100
            let top = SaneSalesChartAxisPolicy.yAxisUpperBound(for: revenue)
            #expect(top > revenue)
            #expect(revenue < 3 || top <= revenue * 2)
        }
        #expect(SaneSalesChartAxisPolicy.compactCurrencyLabel(for: 3_000, currency: "USD") == "$3K")
        #expect(SaneSalesChartAxisPolicy.compactCurrencyLabel(for: 3_500, currency: "USD") == "$3.5K")
        #expect(SaneSalesChartAxisPolicy.compactCurrencyLabel(for: 2_000_000, currency: "EUR") == "EUR 2M")
    }

    @Test("Chart dates sit on the middle of their day and never touch or run off the edge")
    func chartDatesFitTheWidth() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func days(_ count: Int) throws -> [Date] {
            try (0 ..< count).map { try #require(calendar.date(byAdding: .day, value: $0 - count + 1, to: today)) }
        }
        let wide = try SaneSalesChartAxisPolicy.xAxisDates(for: days(7), plotWidth: 600, labelWidth: 36)
        #expect(wide.count == 7)
        #expect(wide.allSatisfy { calendar.component(.hour, from: $0) == 12 })
        // A small iPhone has no room for seven weekdays, so every other one shows.
        #expect(try SaneSalesChartAxisPolicy.xAxisDates(for: days(7), plotWidth: 260, labelWidth: 36).count == 4)
        for count in [1, 14, 30, 90, 180] {
            let all = try days(count)
            let shown = SaneSalesChartAxisPolicy.xAxisDates(for: all, plotWidth: 260, labelWidth: 56)
            #expect(!shown.isEmpty)
            let centers = shown.compactMap { date in
                all.firstIndex(of: calendar.startOfDay(for: date)).map { (CGFloat($0) + 0.5) * 260 / CGFloat(count) }
            }
            #expect(zip(centers, centers.dropFirst()).allSatisfy { $1 - $0 >= 62 })
            #expect(centers.allSatisfy { $0 + 28 <= 266 && $0 - 28 >= -6 })
            // As much empty room on the left as on the right, give or take a day.
            let left = try #require(centers.first), right = try #require(centers.last)
            #expect(abs(left - (260 - right)) <= 260 / CGFloat(count) + 0.01)
        }
        #expect(SaneSalesChartAxisPolicy.xAxisDates(for: [], plotWidth: 300, labelWidth: 36).isEmpty)

        // A quiet shop: three sale days spread over 200 days still get evenly spaced dates.
        let quiet = try [days(200)[0], days(200)[150], today]
        #expect(SaneSalesChartAxisPolicy.daySpan(of: quiet) == 200)
        let shown = SaneSalesChartAxisPolicy.xAxisDates(for: quiet, plotWidth: 600, labelWidth: 56)
        #expect(shown.count == 7)
        let gaps = zip(shown, shown.dropFirst()).compactMap { calendar.dateComponents([.day], from: $0, to: $1).day }
        #expect(gaps.allSatisfy { $0 == 30 })
    }

    @Test("A long history is drawn in weeks or months without losing a sale")
    func longHistoryGroupsBars() throws {
        #expect(SaneSalesChartAxisPolicy.barUnit(forDaySpan: 90) == .day)
        #expect(SaneSalesChartAxisPolicy.barUnit(forDaySpan: 300) == .weekOfYear)
        #expect(SaneSalesChartAxisPolicy.barUnit(forDaySpan: 900) == .month)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = try (0 ..< 900).map { offset in
            try DailySales(
                date: #require(calendar.date(byAdding: .day, value: offset - 899, to: today)),
                revenue: 100 + offset,
                orderCount: 1
            )
        }
        for unit in [Calendar.Component.day, .weekOfYear, .month] {
            let bars = SaneSalesChartAxisPolicy.bars(from: days, unit: unit)
            #expect(bars.reduce(0) { $0 + $1.revenue } == days.reduce(0) { $0 + $1.revenue })
            #expect(bars.reduce(0) { $0 + $1.orderCount } == 900)
            let domain = SaneSalesChartAxisPolicy.xAxisDomain(for: days.map(\.date), unit: unit)
            #expect(bars.allSatisfy { domain.contains($0.date) })
        }
        #expect(SaneSalesChartAxisPolicy.bars(from: days, unit: .month).count <= 31)
    }

    @Test("One day of sales draws a bar, not a slab across the chart")
    func barWidthIsCapped() {
        #expect(SaneSalesChartAxisPolicy.barWidth(plotWidth: 780, barCount: 1) == 96)
        #expect(SaneSalesChartAxisPolicy.barWidth(plotWidth: 320, barCount: 1) == 96)
        #expect(SaneSalesChartAxisPolicy.barWidth(plotWidth: 780, barCount: 7) == nil)
        #expect(SaneSalesChartAxisPolicy.barWidth(plotWidth: 0, barCount: 0) == nil)
    }

    @Test("The watch stores the summary the iPhone sends, and forgets it when stores are disconnected")
    func watchSyncRoundTrip() throws {
        let phoneName = "WatchSyncPhone-\(UUID().uuidString)", watchName = "WatchSyncWatch-\(UUID().uuidString)"
        let phone = try #require(UserDefaults(suiteName: phoneName))
        let watch = try #require(UserDefaults(suiteName: watchName))
        defer {
            phone.removePersistentDomain(forName: phoneName)
            watch.removePersistentDomain(forName: watchName)
        }

        SharedStore.writeSalesSnapshot(from: DemoData.allOrders, defaults: phone)
        let sent = try #require(SharedStore.loadSalesSnapshot(defaults: phone))
        #expect(WatchSyncPayload.store(WatchSyncPayload.context(defaults: phone), defaults: watch))
        #expect(SharedStore.loadSalesSnapshot(defaults: watch) == sent)

        // An empty or damaged message must not wipe good data.
        #expect(!WatchSyncPayload.store([:], defaults: watch))
        #expect(!WatchSyncPayload.store([WatchSyncPayload.snapshotKey: Data("broken".utf8)], defaults: watch))
        #expect(SharedStore.loadSalesSnapshot(defaults: watch) == sent)

        SharedStore.clearSharedSalesData(defaults: phone)
        #expect(WatchSyncPayload.store(WatchSyncPayload.context(defaults: phone), defaults: watch))
        #expect(SharedStore.loadSalesSnapshot(defaults: watch) == nil)
    }

    @Test("Empty orders produce zero metrics")
    func emptyMetrics() {
        let metrics = SalesMetrics.compute(from: [])
        #expect(metrics.todayRevenue == 0)
        #expect(metrics.todayOrders == 0)
        #expect(metrics.thirtyDayRevenue == 0)
        #expect(metrics.thirtyDayOrders == 0)
        #expect(metrics.monthRevenue == 0)
        #expect(metrics.allTimeRevenue == 0)
        #expect(metrics.dailyBreakdown.isEmpty)
        #expect(metrics.productBreakdown.isEmpty)
    }

    @Test("Today's orders counted correctly")
    func todayOrders() {
        let orders = [
            makeOrder(total: 500),
            makeOrder(total: 1000)
        ]
        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.todayRevenue == 1500)
        #expect(metrics.todayOrders == 2)
    }

    @Test("Refunded orders excluded from metrics")
    func refundedExcluded() {
        let orders = [
            makeOrder(total: 500, status: .paid),
            makeOrder(total: 1000, status: .refunded)
        ]
        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.allTimeRevenue == 500)
        #expect(metrics.allTimeOrders == 1)
    }

    @Test("Partial refunds reduce revenue")
    func partialRefundsReduceRevenue() {
        let orders = [
            makeOrder(total: 1000, refundedAmount: 250),
            makeOrder(total: 500)
        ]
        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.allTimeRevenue == 1250)
        #expect(metrics.allTimeOrders == 2)
    }

    @Test("Product breakdown groups correctly")
    func productBreakdown() {
        let orders = [
            makeOrder(total: 500, productName: "SaneBar"),
            makeOrder(total: 500, productName: "SaneBar"),
            makeOrder(total: 1000, productName: "SaneClip")
        ]
        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.productBreakdown.count == 2)

        let saneBar = metrics.productBreakdown.first { $0.productName == "SaneBar" }
        #expect(saneBar?.revenue == 1000)
        #expect(saneBar?.orderCount == 2)

        let saneClip = metrics.productBreakdown.first { $0.productName == "SaneClip" }
        #expect(saneClip?.revenue == 1000)
        #expect(saneClip?.orderCount == 1)
    }

    @Test("Daily breakdown sorted newest first")
    func dailyBreakdown() throws {
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: Date()))
        let orders = [
            makeOrder(total: 500, date: yesterday),
            makeOrder(total: 1000)
        ]
        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.dailyBreakdown.count == 2)
        #expect(try #require(metrics.dailyBreakdown.first?.date) > metrics.dailyBreakdown.last!.date)
    }

    @Test("Latest paid order ignores refunds and can filter by provider")
    @MainActor
    func latestPaidOrderUsesNewestPaidSale() throws {
        let calendar = Calendar.current
        let olderPaid = try makeOrder(
            id: "older-paid",
            total: 900,
            date: #require(calendar.date(byAdding: .day, value: -3, to: Date())),
            provider: .lemonSqueezy
        )
        let newestRefunded = makeOrder(
            id: "newest-refunded",
            total: 5000,
            status: .refunded,
            provider: .stripe
        )
        let newestPaid = try makeOrder(
            id: "newest-paid",
            total: 1900,
            date: #require(calendar.date(byAdding: .day, value: -1, to: Date())),
            provider: .gumroad
        )

        let manager = SalesManager()
        manager.resetForUITests()
        manager.isPro = true
        manager.orders = [olderPaid, newestRefunded, newestPaid]

        #expect(manager.latestPaidOrder()?.id == "newest-paid")
        #expect(manager.latestPaidOrder(filteredBy: .lemonSqueezy)?.id == "older-paid")
        #expect(manager.latestPaidOrder(filteredBy: .stripe) == nil)
    }

    @Test("Month revenue includes this month only")
    func monthRevenue() throws {
        let lastMonth = try #require(Calendar.current.date(byAdding: .month, value: -1, to: Date()))
        let orders = [
            makeOrder(total: 500),
            makeOrder(total: 1000, date: lastMonth)
        ]
        let metrics = SalesMetrics.compute(from: orders)
        #expect(metrics.monthRevenue == 500)
        #expect(metrics.allTimeRevenue == 1500)
    }

    // MARK: - Order Model

    @Test("Order formats currency correctly")
    func orderFormatting() {
        let order = makeOrder(total: 1250)
        #expect(order.totalDecimal == 12.50)
        #expect(order.isToday)
    }

    @Test("Multi-provider orders aggregate correctly")
    func multiProviderAggregation() {
        let lsOrder = makeOrder(total: 500, productName: "SaneBar")
        let grOrder = Order(
            id: "gr-1",
            orderNumber: nil,
            status: .paid,
            total: 300,
            subtotal: nil,
            tax: nil,
            discountTotal: nil,
            currency: "USD",
            customerEmail: "buyer@example.com",
            customerName: "Buyer",
            productName: "SaneBar",
            variantName: nil,
            createdAt: Date(),
            refundedAt: nil,
            refundedAmount: nil,
            provider: .gumroad,
            totalFormatted: nil,
            subtotalFormatted: nil,
            taxFormatted: nil,
            discountTotalFormatted: nil,
            taxName: nil,
            taxRate: nil,
            taxInclusive: nil,
            receiptURL: nil,
            identifier: nil,
            gumroadSaleID: "sale_abc",
            ipCountry: "US",
            stripePaymentIntentID: nil,
            paymentMethod: nil
        )
        let metrics = SalesMetrics.compute(from: [lsOrder, grOrder])
        #expect(metrics.allTimeRevenue == 800)
        #expect(metrics.allTimeOrders == 2)
        #expect(metrics.productBreakdown.count == 1)
        #expect(metrics.productBreakdown.first?.orderCount == 2)
    }

    @Test("Demo sales are never later than the clock")
    func demoSalesAreInThePast() {
        let orders = DemoData.allOrders
        let now = Date()
        #expect(orders.allSatisfy { $0.createdAt <= now })
        #expect(orders.filter { Calendar.current.isDateInToday($0.createdAt) }.count >= 10)
    }

    @Test("Demo data trends positive for previews")
    func demoDataHasPositiveMomentum() {
        let now = Date()
        let cal = Calendar.current
        let orders = DemoData.allOrders
        let metrics = SalesMetrics.compute(from: orders)

        let todayRevenue = metrics.dailyBreakdown.first(where: { cal.isDateInToday($0.date) })?.revenue ?? 0
        let yesterdayRevenue = metrics.dailyBreakdown.first(where: { cal.isDateInYesterday($0.date) })?.revenue ?? 0

        #expect(todayRevenue > yesterdayRevenue)
        #expect(revenue(from: orders, daysBack: 7, now: now) > revenue(from: orders, daysBack: 14, untilDaysBack: 7, now: now))
        #expect(revenue(from: orders, daysBack: 30, now: now) > revenue(from: orders, daysBack: 60, untilDaysBack: 30, now: now))
    }

    @Test("Demo data marketing screenshot range is not visually flat")
    func demoDataMarketingScreenshotRangeIsNotVisuallyFlat() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let end = Date()
        let start = try #require(calendar.date(byAdding: .day, value: -14, to: end))
        let interval = SaneSalesDateRangeStore.normalizedInterval(
            start: start,
            end: end,
            maximumDate: end,
            calendar: calendar
        )
        let series = SaneSalesDateRangeStore.dailySeries(from: DemoData.allOrders, in: interval)
        let nonZeroRevenue = series.map(\.revenue).filter { $0 > 0 }
        let distinctRevenue = Set(nonZeroRevenue)

        #expect(series.count >= 15)
        #expect(distinctRevenue.count >= 6)
        #expect((nonZeroRevenue.max() ?? 0) > (nonZeroRevenue.min() ?? 0) * 2)
    }

    @Test("Custom range helpers normalize dates and fill missing days")
    func customRangeHelpers() throws {
        let calendar = Calendar.current
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 4, day: 10)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 4, day: 8)))
        let interval = SaneSalesDateRangeStore.normalizedInterval(start: start, end: end, maximumDate: start)

        #expect(calendar.isDate(interval.start, inSameDayAs: end))
        #expect(calendar.isDate(interval.end, inSameDayAs: start))
        #expect(SaneSalesDateRangeStore.dayCount(in: interval) == 3)

        let orders = try [
            makeOrder(id: "one", total: 500, date: #require(calendar.date(byAdding: .hour, value: 9, to: end))),
            makeOrder(id: "two", total: 1200, date: #require(calendar.date(byAdding: .hour, value: 12, to: start)))
        ]
        let series = SaneSalesDateRangeStore.dailySeries(from: orders, in: interval)

        #expect(series.count == 3)
        #expect(series[0].revenue == 500)
        #expect(series[1].revenue == 0)
        #expect(series[2].revenue == 1200)
    }

    @Test("A chart keeps every day's sales when clocks change at midnight")
    func dailySeriesAcrossMidnightClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        // Santiago skips midnight to 1 AM on 6 September 2026.
        calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 4)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 9, hour: 23)))
        let changeDay = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 12)))
        #expect(calendar.component(.hour, from: calendar.startOfDay(for: changeDay)) == 1)

        let orders = try (4 ... 9).map { day in
            try makeOrder(
                id: "day-\(day)", total: 100,
                date: #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: 12)))
            )
        }
        let series = SaneSalesDateRangeStore.dailySeries(
            from: orders, in: DateInterval(start: start, end: end), calendar: calendar
        )
        #expect(series.map(\.revenue) == [100, 100, 100, 100, 100, 100])
        let dayAfter = calendar.startOfDay(for: changeDay.addingTimeInterval(86400))
        #expect(calendar.endOfDay(for: changeDay) == dayAfter.addingTimeInterval(-1))
        let fromChangeDay = DateInterval(start: calendar.startOfDay(for: changeDay), end: end)
        #expect(SaneSalesDateRangeStore.dayCount(in: fromChangeDay, calendar: calendar) == 4)
        #expect(SaneSalesChartAxisPolicy.daySpan(of: [changeDay, end], calendar: calendar) == 4)
    }

    @Test("Today's revenue is read live, so yesterday's sales stop counting at midnight")
    func revenueTodayIsLive() throws {
        let now = Date()
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: now))
        let orders = [makeOrder(total: 700, date: now, refundedAmount: 200), makeOrder(total: 900, status: .refunded, date: now)]
        #expect(SalesMetrics.revenueToday(from: orders, currency: "USD", now: now) == 500)
        #expect(SalesMetrics.revenueToday(from: orders, currency: "USD", now: tomorrow) == 0)
    }

    @Test("Thirty days means today and the 29 days before it")
    func thirtyDayWindow() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let first = try #require(calendar.date(byAdding: .day, value: -29, to: today))
        let metrics = SalesMetrics.compute(from: [
            makeOrder(total: 100, date: first),
            makeOrder(total: 1000, date: first.addingTimeInterval(-1))
        ])
        #expect(metrics.thirtyDayRevenue == 100)
    }

    @Test("A store that fails to load keeps its sales; a disconnected store loses them")
    func failedStoreKeepsItsSales() {
        let loaded = LoadedSales(
            orders: [
                makeOrder(id: "ls-old", total: 100, provider: .lemonSqueezy),
                makeOrder(id: "stripe-old", total: 1000, provider: .stripe),
                makeOrder(id: "gumroad-old", total: 5000, provider: .gumroad)
            ],
            products: [], stores: []
        )
        let updated = loaded.updated(with: [
            ProviderResult(provider: .lemonSqueezy, orders: [makeOrder(id: "ls-new", total: 200, provider: .lemonSqueezy)]),
            ProviderResult(provider: .stripe, error: .rateLimited)
        ])
        #expect(Set(updated.orders.map(\.id)) == ["ls-new", "stripe-old"])
        #expect(SalesMetrics.compute(from: updated.orders).allTimeRevenue == 1200)
    }

    @Test("A slow refresh can't bring back data that was dropped while it ran")
    @MainActor
    func droppedRefreshStaysDropped() async {
        let manager = SalesManager()
        manager.resetForUITests()
        defer { manager.resetForUITests() }
        let provider = GatedProvider(order: makeOrder(id: "late", total: 900, provider: .stripe))
        manager.providersForTesting = [provider]
        manager.isStripeConnected = true
        manager.updateProAccess(isPaidPro: true)

        let refresh = Task { await manager.refresh() }
        await provider.waitUntilAsked()
        #expect(manager.isLoading)
        manager.discardRunningRefresh()
        await provider.answer()
        await refresh.value

        #expect(!manager.orders.contains { $0.id == "late" })
        #expect(!manager.isLoading)
    }

    @Test("Leaving the screen that asked for a refresh doesn't cancel it")
    @MainActor
    func refreshOutlivesItsScreen() async {
        let manager = SalesManager()
        manager.resetForUITests()
        defer { manager.resetForUITests() }
        let provider = GatedProvider(order: makeOrder(id: "late", total: 900, provider: .stripe))
        manager.providersForTesting = [provider]
        manager.isStripeConnected = true
        manager.updateProAccess(isPaidPro: true)

        let screen = Task { await manager.refresh() }
        await provider.waitUntilAsked()
        screen.cancel()
        // Nothing here should write to the saved data that other tests read.
        manager.discardRunningRefresh()
        await provider.answer()
        await screen.value

        #expect(await provider.wasCancelled == false)
    }

    @Test("A second screen sees that a refresh is already running")
    @MainActor
    func secondCallerSeesRunningRefresh() async {
        let manager = SalesManager()
        manager.resetForUITests()
        defer { manager.resetForUITests() }
        let provider = GatedProvider(order: makeOrder(id: "late", total: 900, provider: .stripe))
        manager.providersForTesting = [provider]
        manager.isStripeConnected = true
        manager.updateProAccess(isPaidPro: true)

        let first = Task { await manager.refresh() }
        let second = Task { manager.isLoading }
        #expect(await second.value)
        await provider.waitUntilAsked()
        manager.discardRunningRefresh()
        await provider.answer()
        await first.value
    }

    @Test("Saved amounts are marked current only after every store answered")
    func savedAmountsMark() async throws {
        let suiteName = "SaneSalesAmountsMark-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cache = CacheService(defaults: defaults)

        await cache.cacheSalesData(orders: [makeOrder()], products: [], stores: [], amountsAreCurrent: false)
        #expect(await cache.hasCurrentAmounts == false)
        await cache.cacheSalesData(orders: [makeOrder()], products: [], stores: [], amountsAreCurrent: true)
        #expect(await cache.hasCurrentAmounts)
        await cache.cacheSalesData(orders: [], products: [], stores: [], amountsAreCurrent: false)
        #expect(await cache.hasCurrentAmounts)
    }

    @Test("Refunded orders don't choose the currency while there are paid ones")
    func paidOrdersChooseCurrency() {
        let refunded = (0 ..< 3).map { _ in makeOrder(status: .refunded, currency: "EUR") }
        #expect((refunded + [makeOrder()]).mainCurrency == "USD")
        #expect(refunded.mainCurrency == "EUR")
    }

    @Test("Totals count one currency and say what they leave out")
    @MainActor
    func mixedCurrencyTotals() {
        let manager = SalesManager()
        manager.resetForUITests()
        defer { manager.resetForUITests() }
        manager.updateProAccess(isPaidPro: true)
        manager.orders = [
            makeOrder(id: "a", total: 5000, provider: .lemonSqueezy),
            makeOrder(id: "b", total: 1000, provider: .gumroad, currency: "usd"),
            makeOrder(id: "c", total: 500_000, provider: .stripe, currency: "JPY")
        ]

        #expect(manager.primaryCurrency == "USD")
        #expect(manager.metrics(filteredBy: nil).allTimeRevenue == 6000)
        #expect(manager.otherCurrencyNote(filteredBy: nil) == "USD sales only. 1 order in other currencies not counted.")
        #expect(SalesMetrics.revenueToday(from: manager.orders, currency: manager.primaryCurrency) == 6000)

        // One store alone counts in its own currency.
        #expect(manager.currency(filteredBy: .stripe) == "JPY")
        #expect(manager.metrics(filteredBy: .stripe).allTimeRevenue == 500_000)
        #expect(manager.otherCurrencyNote(filteredBy: .stripe) == nil)

        let summary = SharedSalesSnapshot.make(from: manager.orders, lastUpdated: Date())
        #expect(summary.currency == "USD")
        #expect(summary.allTimeRevenue == 6000)
    }

    @Test("A currency tie picks the same one every time")
    func currencyTie() {
        let orders = [makeOrder(currency: "USD"), makeOrder(currency: "EUR"), makeOrder(currency: "usd"), makeOrder(currency: "eur")]
        for _ in 0 ..< 20 {
            #expect(orders.shuffled().mainCurrency == "EUR")
        }
        #expect([Order]().mainCurrency == nil)
    }

    @Test("A saved summary keeps the time of its own sync")
    func snapshotKeepsItsSyncTime() throws {
        let suiteName = "SaneSalesSnapshotAge-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let syncedAt = Date(timeIntervalSinceNow: -3 * 86400)
        SharedStore.writeSalesSnapshot(from: [makeOrder()], lastUpdated: syncedAt, defaults: defaults)
        #expect(SharedStore.loadSalesSnapshot(defaults: defaults)?.lastUpdated == syncedAt)
    }

    @Test("Launch overrides persist a custom screenshot range before the view tree loads")
    func launchOverridesPersistCustomRange() throws {
        let suiteName = "SaneSalesLaunchOverridesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 4, day: 22, hour: 12)))

        SaneSalesLaunchOverrides.applyPersistentUIState(
            arguments: [
                "SaneSales",
                "--force-pro-mode",
                "--screenshot-custom-range-start", "2026-04-04",
                "--screenshot-custom-range-end", "2026-04-18"
            ],
            userDefaults: defaults,
            now: now,
            calendar: calendar
        )

        #expect(defaults.string(forKey: SaneSalesDateRangeStore.selectedRangeKey) == TimeRange.custom.rawValue)

        let storedStart = Date(timeIntervalSince1970: defaults.double(forKey: SaneSalesDateRangeStore.customStartKey))
        let storedEnd = Date(timeIntervalSince1970: defaults.double(forKey: SaneSalesDateRangeStore.customEndKey))

        #expect(try calendar.isDate(storedStart, inSameDayAs: #require(calendar.date(from: DateComponents(year: 2026, month: 4, day: 4)))))
        #expect(try calendar.isDate(storedEnd, inSameDayAs: #require(calendar.date(from: DateComponents(year: 2026, month: 4, day: 18)))))

        SaneSalesLaunchOverrides.applyPersistentUIState(
            arguments: ["SaneSales", "--selected-range=7D"], userDefaults: defaults, now: now, calendar: calendar
        )
        #expect(defaults.string(forKey: SaneSalesDateRangeStore.selectedRangeKey) == TimeRange.sevenDays.rawValue)
    }

    @Test("Sales manager filters plan scoped orders inside a selected interval")
    @MainActor
    func salesManagerIntervalFiltering() throws {
        let manager = SalesManager()
        manager.resetForUITests()
        manager.isPro = true

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let inRangeDate = try #require(calendar.date(byAdding: .day, value: -2, to: today))
        let outOfRangeDate = try #require(calendar.date(byAdding: .day, value: -10, to: today))

        manager.orders = [
            makeOrder(id: "recent", total: 900, date: inRangeDate),
            makeOrder(id: "older", total: 700, date: outOfRangeDate)
        ]

        let interval = try SaneSalesDateRangeStore.normalizedInterval(
            start: #require(calendar.date(byAdding: .day, value: -3, to: today)),
            end: today,
            maximumDate: today
        )

        let filtered = manager.planScopedOrders(filteredBy: nil, in: interval)
        #expect(filtered.map(\.id) == ["recent"])
        #expect(manager.metrics(filteredBy: nil, in: interval, scopedToPlan: true).allTimeRevenue == 900)
    }

    @Test("Expired free users cannot read plan scoped live orders")
    @MainActor
    func expiredFreeUsersCannotReadPlanScopedLiveOrders() {
        let manager = SalesManager()
        manager.resetForUITests()
        manager.orders = [makeOrder(id: "blocked", total: 900)]
        manager.trialState = .expired(
            startedAt: Date(timeIntervalSince1970: 1_775_520_000),
            expiresAt: Date(timeIntervalSince1970: 1_776_124_800)
        )
        manager.isPro = false

        #expect(manager.planScopedOrders(filteredBy: nil).isEmpty)
        #expect(manager.latestPaidOrder() == nil)
        #expect(manager.metrics(filteredBy: nil, scopedToPlan: true).allTimeRevenue == 0)
    }

    @Test("Losing Pro access clears loaded and shared sales data")
    @MainActor
    func losingProAccessClearsLoadedAndSharedSalesData() {
        let manager = SalesManager()
        manager.resetForUITests()
        defer { manager.resetForUITests() }

        manager.orders = [makeOrder(id: "private", total: 900)]
        manager.metrics = SalesMetrics.compute(from: manager.orders)
        manager.isPro = true
        SharedStore.writeSalesSnapshot(from: manager.orders)

        #expect(!manager.orders.isEmpty)
        #expect(SharedStore.loadSalesSnapshot() != nil)

        manager.updateProAccess(isPaidPro: false)

        #expect(manager.orders.isEmpty)
        #expect(manager.metrics == .empty)
        #expect(SharedStore.loadSalesSnapshot() == nil)
    }

    /// Revenue over whole calendar days: `daysBack: 7` is today plus the 6 days
    /// before it. Clock-time windows made the demo-data test fail before ~6:30 pm,
    /// because today's demo orders later in the day counted as "in the future".
    private func revenue(from orders: [Order], daysBack: Int, untilDaysBack: Int = 0, now: Date) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let start = cal.date(byAdding: .day, value: -(daysBack - 1), to: today) ?? today
        let end = untilDaysBack == 0
            ? (cal.date(byAdding: .day, value: 1, to: today) ?? now)
            : (cal.date(byAdding: .day, value: -(untilDaysBack - 1), to: today) ?? today)

        return orders
            .filter { $0.status == .paid && $0.createdAt >= start && $0.createdAt < end }
            .reduce(0) { $0 + $1.netTotal }
    }

    @Test("Saved summary starts a new day and month at zero")
    func savedSummaryRollsOver() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        func day(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
        }
        let saved = SharedSalesSnapshot(
            todayRevenue: 500, todayOrders: 2, thirtyDayRevenue: 900, thirtyDayOrders: 4,
            monthRevenue: 800, monthOrders: 3, allTimeRevenue: 5000, allTimeOrders: 20,
            currency: "USD", providerRows: [], recentRows: [], lastUpdated: try day(12, 30, 21)
        )

        #expect(saved.asOf(try day(12, 30, 23), calendar: calendar) == saved)

        let nextDay = saved.asOf(try day(12, 31, 0), calendar: calendar)
        #expect(nextDay.todayRevenue == 0 && nextDay.todayOrders == 0)
        #expect(nextDay.monthRevenue == 800 && nextDay.allTimeRevenue == 5000)

        let nextMonth = saved.asOf(try day(12, 31, 0).addingTimeInterval(86400), calendar: calendar)
        #expect(nextMonth.monthRevenue == 0 && nextMonth.monthOrders == 0)
    }
}

/// Answers only when the test says so, to stand in for a slow network.
private actor GatedProvider: SalesProvider {
    nonisolated let providerType: SalesProviderType = .stripe
    private let order: Order
    private var isAsked = false
    private var isAnswered = false
    private(set) var wasCancelled = false
    private var askedWaiters: [CheckedContinuation<Void, Never>] = []
    private var answerWaiters: [CheckedContinuation<Void, Never>] = []

    init(order: Order) {
        self.order = order
    }

    func waitUntilAsked() async {
        guard !isAsked else { return }
        await withCheckedContinuation { askedWaiters.append($0) }
    }

    func answer() {
        isAnswered = true
        answerWaiters.forEach { $0.resume() }
        answerWaiters = []
    }

    func fetchAllOrders() async throws -> [Order] {
        isAsked = true
        askedWaiters.forEach { $0.resume() }
        askedWaiters = []
        if !isAnswered {
            await withCheckedContinuation { answerWaiters.append($0) }
        }
        wasCancelled = Task.isCancelled
        return [order]
    }

    func fetchOrders(page _: Int, pageSize _: Int) async throws -> OrdersPage {
        OrdersPage(orders: [order], currentPage: 1, lastPage: 1, hasMore: false)
    }

    func fetchProducts() async throws -> [Product] {
        []
    }

    func fetchStore() async throws -> Store {
        Store(
            id: "acct_1", name: "Test", slug: nil, currency: "USD", totalRevenue: 900, thirtyDayRevenue: 0,
            provider: .stripe, url: nil, avatarURL: nil, plan: nil, country: nil, countryNicename: nil,
            totalSales: nil, thirtyDaySales: nil, createdAt: nil, gumroadUserID: nil, stripeAccountID: nil,
            stripeEmail: nil
        )
    }

    func validateAPIKey(_: String) async throws -> Bool {
        true
    }
}
