import SaneUI
import SwiftUI

struct OrdersEmptyStateCopy: Equatable {
    let title: String
    let message: String
    let details: [String]
    let secondaryActionTitle: String

    static func make(
        isConnected: Bool,
        isPro: Bool,
        cachedOrderCount: Int,
        rangeLabel: String
    ) -> OrdersEmptyStateCopy {
        guard isConnected else {
            return OrdersEmptyStateCopy(
                title: "No Orders Yet",
                message: "Connect a provider to turn this into your live order feed for customers, products, and today's sales.",
                details: [
                    "See the latest sales as they come in",
                    "Search by customer, product, or order ID",
                    "Connect a live store to use live data"
                ],
                secondaryActionTitle: "Open Provider Settings"
            )
        }

        guard cachedOrderCount > 0 else {
            return OrdersEmptyStateCopy(
                title: "No Synced Orders Yet",
                message: "Your providers are connected, but SaneSales has not synced any orders yet. Refresh now or check the connected provider settings.",
                details: [
                    "Refresh to fetch the latest sales",
                    "Manage provider settings if a key changed",
                    "New sales will appear here after the first sync"
                ],
                secondaryActionTitle: "Open Provider Settings"
            )
        }

        if isPro {
            return OrdersEmptyStateCopy(
                title: "No Orders in Range",
                message: "Your providers are connected and \(cachedOrderCount) cached \(cachedOrderCount == 1 ? "order is" : "orders are") available, but none match \(rangeLabel).",
                details: [
                    "Selected range: \(rangeLabel)",
                    "Cached orders: \(cachedOrderCount)",
                    "Switch ranges or refresh to confirm the latest data"
                ],
                secondaryActionTitle: "Show All Orders"
            )
        }

        return OrdersEmptyStateCopy(
            title: "No Orders Today",
            message: "Your providers are connected, but there are no orders today. Pro unlocks custom ranges and full order history.",
            details: [
                "Basic shows today's orders only",
                "Cached orders: \(cachedOrderCount)",
                "Connect a live store for custom ranges and full history"
            ],
            secondaryActionTitle: "Open Provider Settings"
        )
    }
}

extension TimeRange {
    var accessibilityToken: String {
        switch self {
        case .today:
            return "today"
        case .sevenDays:
            return "sevenDays"
        case .thirtyDays:
            return "thirtyDays"
        case .allTime:
            return "allTime"
        case .custom:
            return "custom"
        }
    }
}

/// Shared size and outline for the controls that sit beside each other above the numbers
/// (store menu, date buttons, custom range row), so they line up.
enum SalesControlMetrics {
    static let rowHeight: CGFloat = 44
    static let cornerRadius: CGFloat = 12
    /// Space under the Mac toolbar. iPhone and iPad navigation bars bring their own.
    #if os(macOS)
        static let contentTopPadding: CGFloat = 12
    #else
        static let contentTopPadding: CGFloat = 0
    #endif
}

struct SalesControlBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: SalesControlMetrics.cornerRadius, style: .continuous)
            .fill(Color.salesControlSurface)
            .overlay(
                RoundedRectangle(cornerRadius: SalesControlMetrics.cornerRadius, style: .continuous)
                    .stroke(Color.salesPanelStroke, lineWidth: 1)
            )
    }
}

extension Text {
    /// The system hint color is close to black on these dark pages.
    static func apiKeyPrompt(_ text: String) -> Text {
        Text(text).foregroundStyle(.white.opacity(0.7))
    }
}

extension View {
    /// The same box as the other controls, for pasting an API key.
    func apiKeyFieldStyle() -> some View {
        textFieldStyle(.plain)
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(minHeight: SalesControlMetrics.rowHeight)
            .background(SalesControlBackground())
    }
}

/// Lays the date buttons out evenly: equal widths when there is room, otherwise the same space
/// around every label. It never offers a label less than its own width, so no text is cut.
struct EvenSegmentsLayout: Layout {
    static func widths(ideal: [CGFloat], available: CGFloat) -> [CGFloat] {
        guard let widest = ideal.max() else { return [] }
        let count = CGFloat(ideal.count)
        if available >= widest * count {
            return ideal.map { _ in available / count }
        }
        let extra = max(0, available - ideal.reduce(0, +)) / count
        return ideal.map { $0 + extra }
    }

    private func idealSizes(_ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let sizes = idealSizes(subviews)
        let minimum = sizes.map(\.width).reduce(0, +)
        // An endless offer is answered with an endless width, so a row knows this control can grow.
        return CGSize(width: max(proposal.width ?? minimum, minimum), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let widths = Self.widths(ideal: idealSizes(subviews).map(\.width), available: bounds.width)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width
        }
    }
}

struct SalesDateRangePicker: View {
    let scope: String
    let selectedRange: TimeRange
    let isRangeLocked: (TimeRange) -> Bool
    let onSelect: (TimeRange) -> Void

    private let inset: CGFloat = 4

    var body: some View {
        // All five labels always share one text size. The whole row steps down together when the
        // screen is too narrow, instead of single labels shrinking or ending in "...".
        ViewThatFits(in: .horizontal) {
            buttonRow(fontSize: 15, labelPadding: 10)
            buttonRow(fontSize: 14, labelPadding: 7)
            buttonRow(fontSize: 13, labelPadding: 5)
            buttonRow(fontSize: 12, labelPadding: 3)
        }
    }

    private func buttonRow(fontSize: CGFloat, labelPadding: CGFloat) -> some View {
        EvenSegmentsLayout {
            ForEach(TimeRange.allCases, id: \.self) { range in
                Button {
                    onSelect(range)
                } label: {
                    HStack(spacing: 3) {
                        Text(range.rawValue)
                            .lineLimit(1)
                            .fixedSize()
                        if isRangeLocked(range) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8, weight: .bold))
                        }
                    }
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(selectedRange == range ? .white : Color.textMuted)
                    .padding(.horizontal, labelPadding)
                    .frame(maxWidth: .infinity)
                    .frame(height: SalesControlMetrics.rowHeight - inset * 2)
                    .contentShape(Rectangle())
                    .background {
                        if selectedRange == range {
                            RoundedRectangle(
                                cornerRadius: SalesControlMetrics.cornerRadius - inset,
                                style: .continuous
                            )
                            .fill(Color.salesGreen)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(scope).range.\(range.accessibilityToken)")
                .accessibilityValue(selectedRange == range ? "Selected" : (isRangeLocked(range) ? "Locked" : "Available"))
            }
        }
        .padding(inset)
        .background(SalesControlBackground())
    }
}

struct SalesCustomDateRangeSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let startDate: Date
    let endDate: Date
    let maximumDate: Date
    let onApply: (Date, Date) -> Void

    @State private var draftStart: Date
    @State private var draftEnd: Date

    init(
        title: String = "Custom Range",
        startDate: Date,
        endDate: Date,
        maximumDate: Date = Date(),
        onApply: @escaping (Date, Date) -> Void
    ) {
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.maximumDate = maximumDate
        self.onApply = onApply
        _draftStart = State(initialValue: min(startDate, maximumDate))
        _draftEnd = State(initialValue: min(endDate, maximumDate))
    }

    var body: some View {
        #if os(macOS)
            // A Mac sheet draws its toolbar as grey bars and leaves a gap, so this one lays itself out.
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                datePickerSection
                rangeSummaryCard
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(SaneActionButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("customRange.cancelButton")
                    Button("Apply", action: apply)
                        .buttonStyle(SaneActionButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("customRange.applyButton")
                }
            }
            .padding(20)
            .frame(width: 440)
            .background(SaneBackground().ignoresSafeArea())
        #else
            NavigationStack {
                ZStack {
                    SaneBackground().ignoresSafeArea()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            datePickerSection
                            rangeSummaryCard
                        }
                        .padding(20)
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                        .accessibilityIdentifier("customRange.cancelButton")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply", action: apply)
                            .tint(.salesGreen)
                            .accessibilityIdentifier("customRange.applyButton")
                    }
                }
            }
        #endif
    }

    private func apply() {
        let interval = normalizedInterval
        onApply(interval.start, interval.end)
        dismiss()
    }

    private var datePickerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dates")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)

            VStack(spacing: 0) {
                datePickerRow(
                    title: "Start",
                    icon: "calendar",
                    selection: startBinding,
                    accessibilityIdentifier: "customRange.startDatePicker"
                )
                GlassDivider()
                datePickerRow(
                    title: "End",
                    icon: "calendar.badge.checkmark",
                    selection: endBinding,
                    accessibilityIdentifier: "customRange.endDatePicker"
                )
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.salesControlSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.salesPanelStroke, lineWidth: 1)
                    )
            )
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.salesPanel)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.salesPanelStroke, lineWidth: 1)
                )
        )
    }

    private func datePickerRow(
        title: String,
        icon: String,
        selection: Binding<Date>,
        accessibilityIdentifier: String
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Color.salesGreen)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 12)
            DatePicker(title, selection: selection, in: ...maximumDate, displayedComponents: .date)
                .datePickerStyle(.compact)
                .labelsHidden()
                .tint(.salesGreen)
                .accessibilityLabel(title)
                .accessibilityIdentifier(accessibilityIdentifier)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var rangeSummaryCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock")
                .foregroundStyle(Color.salesGreen)
            VStack(alignment: .leading, spacing: 4) {
                Text("Selected range")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(SaneSalesDateRangeStore.summaryLabel(for: .custom, customStart: draftStart, customEnd: draftEnd))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text("\(SaneSalesDateRangeStore.dayCount(in: normalizedInterval)) days")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.salesControlSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.salesPanelStroke, lineWidth: 1)
                )
        )
    }

    private var startBinding: Binding<Date> {
        Binding(
            get: { draftStart },
            set: { newValue in
                draftStart = clampedDate(newValue)
                if draftStart > draftEnd {
                    draftEnd = draftStart
                }
            }
        )
    }

    private var endBinding: Binding<Date> {
        Binding(
            get: { draftEnd },
            set: { newValue in
                draftEnd = clampedDate(newValue)
                if draftEnd < draftStart {
                    draftStart = draftEnd
                }
            }
        )
    }

    private func clampedDate(_ date: Date) -> Date {
        min(date, maximumDate)
    }

    private var normalizedInterval: DateInterval {
        SaneSalesDateRangeStore.normalizedInterval(start: draftStart, end: draftEnd, maximumDate: maximumDate)
    }
}
