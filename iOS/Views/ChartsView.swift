import Charts
import SwiftUI

struct ChartsView: View {
    @Environment(\.colorScheme) private var colorScheme
    let dailySales: [DailySales]
    var currency: String = "USD"
    @State private var selectedDate: Date?
    @State private var chartWidth: CGFloat = 0
    #if os(macOS)
        @ScaledMetric(relativeTo: .callout) private var weekdayLabelWidth: CGFloat = 30
        @ScaledMetric(relativeTo: .callout) private var dayLabelWidth: CGFloat = 46
    #else
        @ScaledMetric(relativeTo: .callout) private var weekdayLabelWidth: CGFloat = 36
        @ScaledMetric(relativeTo: .callout) private var dayLabelWidth: CGFloat = 56
    #endif

    private var selectedDay: DailySales? {
        guard let selectedDate else { return nil }
        return bars.first { isSameBar($0.date, selectedDate) }
    }

    private var daySpan: Int {
        SaneSalesChartAxisPolicy.daySpan(of: dailySales.map(\.date))
    }

    private var barUnit: Calendar.Component {
        SaneSalesChartAxisPolicy.barUnit(forDaySpan: daySpan)
    }

    private var bars: [DailySales] {
        SaneSalesChartAxisPolicy.bars(from: dailySales, unit: barUnit)
    }

    private var yAxisTop: Decimal {
        SaneSalesChartAxisPolicy.yAxisUpperBound(for: bars.map(\.revenueDecimal).max() ?? 0)
    }

    private var yAxisValues: [Decimal] {
        SaneSalesChartAxisPolicy.yAxisValues(upTo: yAxisTop)
    }

    private func isSameBar(_ lhs: Date, _ rhs: Date) -> Bool {
        Calendar.current.isDate(lhs, equalTo: rhs, toGranularity: barUnit)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Chart(bars) { day in
                BarMark(
                    x: .value("Date", day.date, unit: barUnit),
                    y: .value("Revenue", day.revenueDecimal),
                    width: SaneSalesChartAxisPolicy.barWidth(plotWidth: chartWidth, barCount: bars.count).map { .fixed($0) } ?? .automatic
                )
                .foregroundStyle(
                    selectedDate == nil || isSameBar(day.date, selectedDate ?? .distantPast)
                        ? LinearGradient(
                            colors: [Color.salesGreen, Color.salesGreen.opacity(0.6)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        : LinearGradient(
                            colors: [Color.salesGreen.opacity(0.25), Color.salesGreen.opacity(0.15)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                )
                .cornerRadius(4)
            }
            .chartXSelection(value: $selectedDate)
            .chartXScale(domain: SaneSalesChartAxisPolicy.xAxisDomain(for: dailySales.map(\.date), unit: barUnit))
            .chartYScale(
                domain: 0...yAxisTop,
                // Room for the top half of the highest label.
                range: .plotDimension(startPadding: 0, endPadding: 10)
            )
            .chartYAxis {
                AxisMarks(position: .leading, values: yAxisValues) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [4]))
                        .foregroundStyle(Color.primary.opacity(0.15))
                    AxisValueLabel {
                        if let decimal = value.as(Decimal.self) {
                            Text(SaneSalesChartAxisPolicy.compactCurrencyLabel(for: decimal, currency: currency))
                                .font(.callout)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: xAxisDates) { value in
                    // Charts starts a label at the bar's middle and drops one that runs past the edge.
                    // A one-point box with the text spilling out evenly is centered and always drawn.
                    AxisValueLabel(collisionResolution: .disabled, horizontalSpacing: 0, verticalSpacing: 8) {
                        if let date = value.as(Date.self) {
                            Text(xAxisLabel(for: date))
                                .font(.callout)
                                .foregroundStyle(.white)
                                .fixedSize()
                                .frame(width: 1)
                        }
                    }
                }
            }

            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }

            // Selection overlay
            if let day = selectedDay {
                selectedDayOverlay(day)
            }
        }
        .accessibilityLabel("Revenue chart covering \(daySpan) days")
    }

    private func selectedDayOverlay(_ day: DailySales) -> some View {
        HStack(spacing: 8) {
            Text(barName(for: day.date))
                .font(.callout.weight(.medium))
            Text(formatCents(day.revenue))
                .font(.callout.weight(.bold))
            Text("\(day.orderCount) orders")
                .font(.callout)
                .foregroundStyle(Color.textMuted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(colorScheme == .dark
                    ? Color.white.opacity(0.12)
                    : Color.black.opacity(0.06))
        )
    }

    private func barName(for date: Date) -> String {
        switch barUnit {
        case .month: date.formatted(.dateTime.month(.abbreviated).year())
        case .weekOfYear: "Week of \(date.formatted(.dateTime.month(.abbreviated).day()))"
        default: date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private var xAxisLabelWidth: CGFloat {
        switch daySpan {
        case ...7: weekdayLabelWidth
        case ...365: dayLabelWidth
        default: dayLabelWidth * 1.3
        }
    }

    private var xAxisDates: [Date] {
        SaneSalesChartAxisPolicy.xAxisDates(
            for: SaneSalesChartAxisPolicy.coveredDays(of: dailySales.map(\.date), unit: barUnit),
            // The dollar labels take about 48 points on the left.
            plotWidth: chartWidth - 48,
            labelWidth: xAxisLabelWidth
        )
    }

    private func xAxisLabel(for date: Date) -> String {
        switch daySpan {
        case ...7: date.formatted(.dateTime.weekday(.abbreviated))
        case ...365: date.formatted(.dateTime.month(.abbreviated).day())
        default: date.formatted(.dateTime.month(.abbreviated).year())
        }
    }

    private func formatCents(_ cents: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.string(from: Decimal(cents) / 100 as NSDecimalNumber) ?? "$\(cents / 100)"
    }
}

enum SaneSalesChartAxisPolicy {
    static func xAxisStride(for pointCount: Int) -> Int {
        switch pointCount {
        case ...7:
            return 1
        case 8...14:
            return 2
        case 15...31:
            return 7
        case 32...90:
            return 14
        default:
            return 30
        }
    }

    /// Days from the first to the last, counting both. "All" only lists days with sales,
    /// so the number of entries says nothing about how much time the chart covers.
    static func daySpan(of days: [Date], calendar: Calendar = .current) -> Int {
        guard let first = days.min(), let last = days.max() else { return 0 }
        let start = calendar.startOfDay(for: first)
        // Measure to midday: a day that starts at 1 AM would otherwise count one day short.
        let end = calendar.startOfDay(for: last).addingTimeInterval(12 * 3600)
        return (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1
    }

    /// One bar per day is a hairline over a long history, so use weeks, then months.
    static func barUnit(forDaySpan span: Int) -> Calendar.Component {
        switch span {
        case ...120: .day
        case ...730: .weekOfYear
        default: .month
        }
    }

    static func bars(from days: [DailySales], unit: Calendar.Component, calendar: Calendar = .current) -> [DailySales] {
        guard unit != .day else { return days }
        return Dictionary(grouping: days) { calendar.dateInterval(of: unit, for: $0.date)?.start ?? $0.date }
            .map { start, group in
                DailySales(
                    date: start,
                    revenue: group.reduce(0) { $0 + $1.revenue },
                    orderCount: group.reduce(0) { $0 + $1.orderCount }
                )
            }
            .sorted { $0.date < $1.date }
    }

    /// One to three days would fill the whole chart with a slab, so a bar never gets wider than this.
    /// Nil leaves the width to Charts.
    static func barWidth(plotWidth: CGFloat, barCount: Int) -> CGFloat? {
        let widest: CGFloat = 96
        guard barCount > 0, plotWidth / CGFloat(barCount) * 0.7 > widest else { return nil }
        return widest
    }

    /// From the start of the first bar to the end of the last one.
    static func xAxisDomain(
        for days: [Date],
        unit: Calendar.Component,
        calendar: Calendar = .current
    ) -> ClosedRange<Date> {
        guard let first = days.min(), let last = days.max(),
              let start = calendar.dateInterval(of: unit, for: first)?.start,
              let end = calendar.dateInterval(of: unit, for: last)?.end
        else { return Date() ... Date() }
        return start ... end
    }

    /// The first and last day the chart draws, once its bars are whole weeks or months.
    static func coveredDays(of days: [Date], unit: Calendar.Component, calendar: Calendar = .current) -> [Date] {
        guard !days.isEmpty else { return [] }
        let domain = xAxisDomain(for: days, unit: unit, calendar: calendar)
        return [domain.lowerBound, domain.upperBound.addingTimeInterval(-1)]
    }

    /// The middle of each day that gets a label: evenly spaced, never touching, and with the
    /// same room left over at both ends of the chart.
    static func xAxisDates(
        for days: [Date],
        plotWidth: CGFloat,
        labelWidth: CGFloat,
        gap: CGFloat = 6,
        calendar: Calendar = .current
    ) -> [Date] {
        guard let first = days.min(), plotWidth > 0 else { return [] }
        let start = calendar.startOfDay(for: first)
        let span = daySpan(of: days, calendar: calendar)
        let dayWidth = plotWidth / CGFloat(span)
        let base = xAxisStride(for: span)
        let step = base * max(1, Int(((labelWidth + gap) / dayWidth / CGFloat(base)).rounded(.up)))
        // The first day whose label clears the dollar amounts, and its mirror image on the right.
        let edge = max(0, Int(((labelWidth / 2 - 6) / dayWidth - 0.5).rounded(.up)))
        let room = span - 1 - 2 * edge
        guard room >= 0 else { return [calendar.date(byAdding: .hour, value: span * 12, to: start) ?? start] }
        let offset = edge + (room % step) / 2
        return stride(from: offset, through: span - 1 - edge, by: step).map { index in
            let day = calendar.date(byAdding: .day, value: index, to: start) ?? start
            return calendar.date(byAdding: .hour, value: 12, to: day) ?? day
        }
    }

    /// Zero, half and the top, so the highest line always sits at the top of the chart.
    static func yAxisValues(upTo top: Decimal) -> [Decimal] {
        [0, top / 2, top]
    }

    static func yAxisUpperBound(for maxRevenue: Decimal) -> Decimal {
        let rawValue = NSDecimalNumber(decimal: maxRevenue).doubleValue
        // Below $2 the whole-dollar labels would repeat ("$1, $1, $0").
        guard rawValue * 1.15 > 2 else { return 2 }

        let target = rawValue * 1.15
        let magnitude = pow(10, floor(log10(target)))
        let normalized = target / magnitude
        // Every top halves to a whole label, so the middle line never reads "$1.5" or "$8" for $7.50.
        let steps: [Double] = magnitude < 10 ? [2, 4, 6, 8, 10] : [1, 1.2, 1.6, 2, 2.4, 3, 4, 5, 6, 8, 10]
        let niceStep = steps.first { normalized <= $0 } ?? 10

        return Decimal(niceStep * magnitude)
    }

    static func compactCurrencyLabel(for value: Decimal, currency: String) -> String {
        let number = NSDecimalNumber(decimal: value).doubleValue
        let absolute = abs(number)
        let prefix = currency.uppercased() == "USD" ? "$" : "\(currency.uppercased()) "

        if absolute >= 1_000_000 {
            return "\(prefix)\(formatCompact(number / 1_000_000))M"
        }
        if absolute >= 1_000 {
            return "\(prefix)\(formatCompact(number / 1_000))K"
        }
        return "\(prefix)\(Int(number.rounded()))"
    }

    private static func formatCompact(_ value: Double) -> String {
        if value >= 10 || value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }
}
