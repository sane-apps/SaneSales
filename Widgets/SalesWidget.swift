import SwiftUI
import WidgetKit

@main
struct SalesWidgetBundle: WidgetBundle {
    var body: some Widget {
        SalesWidget()
    }
}

struct SalesWidget: Widget {
    let kind = "SaneSalesWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SalesWidgetProvider()) { entry in
            SalesWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [Color(red: 0.10, green: 0.16, blue: 0.29), Color(red: 0.03, green: 0.05, blue: 0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .environment(\.colorScheme, .dark)
        }
        .configurationDisplayName("Sales Today")
        .description("See today's revenue and order count.")
        .supportedFamilies({
            #if os(iOS)
                var families: [WidgetFamily] = [.systemSmall, .systemMedium]
                families.append(contentsOf: [.accessoryInline, .accessoryCircular, .accessoryRectangular])
            #elseif os(watchOS)
                let families: [WidgetFamily] = [.accessoryInline, .accessoryCircular, .accessoryRectangular]
            #else
                let families: [WidgetFamily] = [.systemSmall, .systemMedium]
            #endif
            return families
        }())
    }
}

struct SalesWidgetEntry: TimelineEntry {
    let date: Date
    let todayRevenue: Int // cents
    let todayOrders: Int
    let monthRevenue: Int
    let currency: String
    var isLocked: Bool = false

    var todayOrdersLabel: String {
        todayOrders == 1 ? "1 order" : "\(todayOrders) orders"
    }

    var todayRevenueFormatted: String {
        formatCents(todayRevenue)
    }

    var monthRevenueFormatted: String {
        formatCents(monthRevenue)
    }

    var todayRevenueCompact: String {
        formatCompactCents(todayRevenue)
    }

    private func formatCents(_ cents: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.string(from: Decimal(cents) / 100 as NSDecimalNumber) ?? "$\(cents / 100)"
    }

    private func formatCompactCents(_ cents: Int) -> String {
        let amount = Double(cents) / 100
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 0

        guard amount >= 1000 else {
            return formatter.string(from: NSNumber(value: amount)) ?? formatCents(cents)
        }

        let symbol = formatter.currencySymbol ?? "$"
        let compactValue: String = if amount >= 1_000_000 {
            compactNumber(amount / 1_000_000, suffix: "M")
        } else {
            compactNumber(amount / 1000, suffix: "K")
        }
        return "\(symbol)\(compactValue)"
    }

    private func compactNumber(_ value: Double, suffix: String) -> String {
        let text = String(format: "%.1f", value)
        let cleaned = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        return cleaned + suffix
    }

    static let placeholder = SalesWidgetEntry(
        date: Date(),
        todayRevenue: 2500,
        todayOrders: 5,
        monthRevenue: 15000,
        currency: "USD"
    )

    static let empty = SalesWidgetEntry(
        date: Date(),
        todayRevenue: 0,
        todayOrders: 0,
        monthRevenue: 0,
        currency: "USD"
    )

    static let locked = SalesWidgetEntry(
        date: Date(),
        todayRevenue: 0,
        todayOrders: 0,
        monthRevenue: 0,
        currency: "USD",
        isLocked: true
    )
}

struct SalesWidgetView: View {
    let entry: SalesWidgetEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallWidget
            case .systemMedium:
                mediumWidget
            #if os(iOS) || os(watchOS)
                case .accessoryInline:
                    inlineAccessoryWidget
                case .accessoryCircular:
                    circularAccessoryWidget
                case .accessoryRectangular:
                    rectangularWidget
            #endif
            default:
                smallWidget
            }
        }
        .widgetURL(URL(string: entry.isLocked ? "sanesales://license" : "sanesales://dashboard"))
    }

    private var smallWidget: some View {
        Group {
            if entry.isLocked {
                lockedWidgetView
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Today")
                        .font(.caption)
                        .foregroundStyle(.white)
                    Text(entry.todayRevenueFormatted)
                        .font(.title.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(entry.todayOrdersLabel)
                        .font(.caption)
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var mediumWidget: some View {
        Group {
            if entry.isLocked {
                lockedWidgetView
            } else {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Today")
                            .font(.caption)
                            .foregroundStyle(.white)
                        Text(entry.todayRevenueFormatted)
                            .font(.title.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text(entry.todayOrdersLabel)
                            .font(.caption)
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("This Month")
                            .font(.caption)
                            .foregroundStyle(.white)
                        Text(entry.monthRevenueFormatted)
                            .font(.title.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
            }
        }
    }

    private var rectangularWidget: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Sales Today")
                .font(.caption)
            Text(entry.todayRevenueFormatted)
                .font(.title3.bold())
                .minimumScaleFactor(0.6)
            Text(entry.todayOrdersLabel)
                .font(.caption)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var circularAccessoryWidget: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Text("Today")
                    .font(.system(size: 10, weight: .medium))
                Text(entry.todayRevenueCompact)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.5)
            }
            .lineLimit(1)
            .padding(.horizontal, 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sales today: \(entry.todayRevenueFormatted), \(entry.todayOrdersLabel)")
    }

    private var inlineAccessoryWidget: some View {
        ViewThatFits {
            Text("Today \(entry.todayRevenueCompact) · \(entry.todayOrdersLabel)")
            Text("Today \(entry.todayRevenueCompact)")
        }
    }

    private var lockedWidgetView: some View {
        VStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.teal)
            Text("SaneSales Pro")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            Text("Unlock widgets")
                .font(.caption2)
                .foregroundStyle(.white)
            Text("Tap to upgrade")
                .font(.caption2)
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
