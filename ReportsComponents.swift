//
//  ReportsComponents.swift
//  BillsAndBalance
//

import SwiftUI
import Charts
import CoreData

struct LedgerEntrySheetItem: Identifiable {
    let id: NSManagedObjectID
    let entry: LedgerEntry

    init(_ entry: LedgerEntry) {
        self.id = entry.objectID
        self.entry = entry
    }
}

enum ActivityMoneyFormat {
    static func string(usd: Decimal, bitcoin: BitcoinPriceService, fractionDigits: Int = 2) -> String {
        if bitcoin.showInBitcoin {
            let formatted = bitcoin.formatAsSats(usd)
            return formatted.hasPrefix("₿") ? formatted : "₿ \(formatted)"
        }
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.maximumFractionDigits = fractionDigits
        f.minimumFractionDigits = fractionDigits
        return f.string(from: usd as NSDecimalNumber) ?? "$0.00"
    }
}

/// Skinny bar with rounded top corners and a flat base.
/// Each bar displays the full category blend for its own period.
struct WalletActivityBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let width: CGFloat
    let barHeight: CGFloat
    let chartHeight: CGFloat
    var categories: [(name: String, amount: Decimal)] = []
    var isPlaceholder: Bool = false
    var appeared: Bool = true
    var delay: Double = 0
    var onDark: Bool = false

    private var fill: LinearGradient {
        CategoryStyle.chartGradient(categories: categories)
    }

    private func barShape(height: CGFloat) -> UnevenRoundedRectangle {
        let top = min(width * 0.35, max(0, height) / 2)
        let bottom = min(1.5, max(0, height) / 2)
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    var body: some View {
        let visible = appeared || reduceMotion
        let displayedHeight = visible ? barHeight : min(3, barHeight)
        ZStack(alignment: .bottom) {
            if isPlaceholder {
                barShape(height: 3)
                    .fill(onDark ? Color.white.opacity(0.14) : Color.primary.opacity(0.10))
                    .frame(width: width, height: 3)
            }

            if !isPlaceholder {
                barShape(height: displayedHeight)
                    .fill(fill)
                    .frame(width: width, height: displayedHeight)
            }
        }
        .frame(width: width, height: chartHeight, alignment: .bottom)
        .animation(
            reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.86).delay(delay),
            value: appeared
        )
    }
}

struct WalletTotalSpendingAppleCard: View {
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let expenses: Decimal
    let previousPeriodExpenses: Decimal?
    let periodType: ReportsViewModel.WalletPeriod
    let appeared: Bool
    var isCurrentPeriodInProgress: Bool = false
    var anchorDate: Date? = nil

    private var comparisonText: String? {
        guard let previous = previousPeriodExpenses, previous > 0 else { return nil }
        let difference = expenses - previous
        let absDifference = abs(difference)
        let periodName: String = {
            switch periodType {
            case .week: return "last week"
            case .month: return "last month"
            case .year: return "last year"
            }
        }()
        let periodNoun: String = {
            switch periodType {
            case .week: return "week"
            case .month: return "month"
            case .year: return "year"
            }
        }()
        let diffString = ActivityMoneyFormat.string(usd: absDifference, bitcoin: bitcoinPriceService)

        if abs(difference) < 0.01 {
            if isCurrentPeriodInProgress {
                return "So far, you’ve spent about the same as \(periodName) at this time."
            }
            return "You spent about the same as the previous \(periodNoun)."
        }

        let direction = difference > 0 ? "more" : "less"
        if isCurrentPeriodInProgress {
            return "So far, you’ve spent \(diffString) \(direction) than \(periodName) at this time."
        }
        return "You spent \(diffString) \(direction) than the previous \(periodNoun)."
    }

    private var arrowIcon: String? {
        guard let previous = previousPeriodExpenses, previous > 0 else { return nil }
        let difference = expenses - previous
        if abs(difference) < 0.01 { return "arrow.right" }
        return difference > 0 ? "arrow.up" : "arrow.down"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Total Spending")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.78))
                HStack(alignment: .center, spacing: 8) {
                    Text(ActivityMoneyFormat.string(usd: expenses, bitcoin: bitcoinPriceService))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    if let arrowIcon {
                        Image(systemName: arrowIcon)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white)
                            .padding(6)
                            .background(Circle().fill(Color.white.opacity(0.16)))
                    }
                }
                if let comparisonText {
                    Text(comparisonText)
                        .font(.subheadline)
                        .foregroundStyle(Color.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            WalletStackedCategoryBarChart(
                period: periodType,
                appeared: appeared,
                showEveryNthLabel: nil,
                anchorDate: anchorDate
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(activitySnapshotChrome)
    }

    private var activitySnapshotChrome: some View {
        DashboardCardBackground(prominent: true)
    }
}

// MARK: - Stacked Category Bar Chart

struct WalletStackedCategoryBarChart: View {
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let period: ReportsViewModel.WalletPeriod
    let appeared: Bool
    let showEveryNthLabel: Int?
    var anchorDate: Date? = nil

    private var categoryBreakdown: [(period: String, categories: [(name: String, amount: Decimal)])] {
        reportsViewModel.categoryBreakdownByPeriod(period: period, date: anchorDate)
    }

    private var maxValue: Double {
        let values = categoryBreakdown.map { period in
            period.categories.reduce(Decimal(0)) { $0 + $1.amount }
        }.map { ($0 as NSDecimalNumber).doubleValue }
        return max(values.max() ?? 0, 1)
    }

    private var chartCeiling: Double {
        max(maxValue * 1.12, 1)
    }

    private var yAxisValues: [Double] {
        let top = maxValue > 0 ? chartCeiling : 100
        let step = max(top / 4.0, 25.0)
        return [0, step, step * 2, step * 3, top]
    }

    private func formatAmount(_ value: Double) -> String {
        let decimal = Decimal(value)
        if bitcoinPriceService.showInBitcoin {
            return ActivityMoneyFormat.string(usd: decimal, bitcoin: bitcoinPriceService, fractionDigits: 0)
        }
        if value >= 1000 {
            return String(format: "$%.1fk", value / 1000)
        }
        return ActivityMoneyFormat.string(usd: decimal, bitcoin: bitcoinPriceService, fractionDigits: 0)
    }

    private func shouldShowLabel(at index: Int) -> Bool {
        guard let nth = showEveryNthLabel else { return true }
        return index % nth == 0
    }

    private func barHeight(for periodData: (period: String, categories: [(name: String, amount: Decimal)]), chartHeight: CGFloat) -> CGFloat {
        let total = periodData.categories.reduce(Decimal(0)) { $0 + $1.amount }
        let value = (total as NSDecimalNumber).doubleValue
        guard value > 0 else { return 6 }
        return max(8, chartHeight * CGFloat(value / chartCeiling))
    }

    private func xAxisLabel(for periodData: (period: String, categories: [(name: String, amount: Decimal)])) -> String {
        switch period {
        case .year:
            return String(periodData.period.prefix(1))
        case .week, .month:
            return periodData.period
        }
    }

    var body: some View {
        let chartHeight: CGFloat = 180
        let yAxisWidth: CGFloat = 36
        let barWidth: CGFloat = categoryBreakdown.count > 8 ? 12 : 18
        let columnSpacing: CGFloat = categoryBreakdown.count > 8 ? 4 : 6
        let ticks = yAxisValues

        HStack(alignment: .top, spacing: 6) {
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        ForEach(Array(ticks.reversed().enumerated()), id: \.offset) { index, _ in
                            if index > 0 { Spacer(minLength: 0) }
                            Rectangle()
                                .fill(Color.white.opacity(index == ticks.count - 1 ? 0.28 : 0.12))
                                .frame(height: 0.5)
                        }
                    }

                    HStack(alignment: .bottom, spacing: columnSpacing) {
                        ForEach(Array(categoryBreakdown.enumerated()), id: \.offset) { index, periodData in
                            let total = periodData.categories.reduce(Decimal(0)) { $0 + $1.amount }
                            WalletActivityBar(
                                width: barWidth,
                                barHeight: barHeight(for: periodData, chartHeight: chartHeight),
                                chartHeight: chartHeight,
                                categories: periodData.categories,
                                isPlaceholder: total <= 0,
                                appeared: appeared,
                                delay: Double(index) * 0.03,
                                onDark: true
                            )
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(height: chartHeight)

                HStack(spacing: columnSpacing) {
                    ForEach(Array(categoryBreakdown.enumerated()), id: \.offset) { index, periodData in
                        Text(xAxisLabel(for: periodData))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .opacity(shouldShowLabel(at: index) ? 1 : 0)
                    }
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(ticks.reversed().enumerated()), id: \.offset) { index, tick in
                    if index > 0 { Spacer(minLength: 0) }
                    Text(formatAmount(tick))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: yAxisWidth, height: chartHeight, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
    }
}

// MARK: - Compact Stacked Category Bar Chart (for Balance page chip card)

struct CompactWalletStackedCategoryBarChart: View {
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    let period: ReportsViewModel.WalletPeriod
    let appeared: Bool
    var redactsValues: Bool = false

    private let chartHeight: CGFloat = 52

    private var categoryBreakdown: ReportsViewModel.ActivityCategoryBreakdown {
        reportsViewModel.ensureBalanceActivityCache()
        return reportsViewModel.balanceCategoryBreakdown
    }

    var body: some View {
        let breakdown = categoryBreakdown
        let values = breakdown.map { item in
            (item.categories.reduce(Decimal(0)) { $0 + $1.amount } as NSDecimalNumber).doubleValue
        }
        let maxValue = max(values.max() ?? 0, 1)

        GeometryReader { geometry in
            let count = max(breakdown.count, 1)
            let spacing: CGFloat = count > 8 ? 3 : 5
            let available = max(0, geometry.size.width - spacing * CGFloat(count - 1))
            let preferredWidth: CGFloat = count > 8 ? 8 : 12
            let barWidth = min(preferredWidth, available / CGFloat(count))

            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(breakdown.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Spacer(minLength: spacing)
                    }

                    let value = redactsValues ? 0 : values[index]
                    let hasValue = !redactsValues && value > 0
                    let height: CGFloat = {
                        if redactsValues { return chartHeight * 0.42 }
                        return value > 0 ? max(8, chartHeight * CGFloat(value / maxValue)) : 0
                    }()

                    WalletActivityBar(
                        width: barWidth,
                        barHeight: height,
                        chartHeight: chartHeight,
                        categories: redactsValues ? [] : item.categories,
                        isPlaceholder: !redactsValues && !hasValue,
                        appeared: appeared,
                        delay: Double(index) * 0.04
                    )
                }
            }
            .frame(width: geometry.size.width, height: chartHeight, alignment: .bottom)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: chartHeight)
    }
}

struct WalletIncomeFeesRows: View {
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let income: Decimal
    let creditCardSpending: Decimal
    let appeared: Bool
    let onIncomeTap: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            WalletSummaryRow(
                icon: "arrow.down.circle.fill",
                iconColor: .green,
                title: "Income",
                amount: income,
                appeared: appeared,
                onTap: onIncomeTap
            )
            if creditCardSpending > 0 {
                Divider()
                    .padding(.leading, 52)
                CreditCardSpendingRow(
                    icon: "creditcard.fill",
                    iconColor: .blue,
                    title: "Credit Card Spending",
                    amount: creditCardSpending,
                    appeared: appeared
                )
            }
        }
        .background(DashboardCardBackground())
    }
}

struct SalesTaxPaidCard: View {
    let summary: SalesTaxPaidSummary
    var scope: LedgerScope = .all
    @State private var expanded = false
    @State private var showAllFlags = false

    private let flagPreviewLimit = 6

    private var showsConsumer: Bool {
        switch scope {
        case .personal: return true
        case .business: return false
        case .all: return summary.personal > 0 || summary.business == 0
        }
    }

    private var showsBusiness: Bool {
        switch scope {
        case .personal: return summary.business > 0 || !summary.resaleFlags.isEmpty
        case .business: return true
        case .all: return summary.business > 0 || !summary.resaleFlags.isEmpty
        }
    }

    private var headerTotal: Decimal {
        switch scope {
        case .personal: return summary.personal
        case .business: return summary.business
        case .all: return summary.total
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.28)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Sales tax paid")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(MoneyFormatting.currencyString(headerTotal))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sales tax paid")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed, \(MoneyFormatting.currencyString(headerTotal))")
            .accessibilityHint(expanded ? "Collapses sales tax details" : "Expands sales tax details")

            if expanded {
                if showsConsumer {
                    taxTrackerRow(
                        title: "Consumer",
                        caption: "Tax you paid as a shopper",
                        amount: summary.personal
                    )
                }
                if showsBusiness {
                    taxTrackerRow(
                        title: "Business",
                        caption: "Tax paid on business purchases",
                        amount: summary.business
                    )
                    if !summary.resaleFlags.isEmpty {
                        Text("Business COGS / Parts with sales tax is usually exempt under MN ST3.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        let flags = showAllFlags ? summary.resaleFlags : Array(summary.resaleFlags.prefix(flagPreviewLimit))
                        ForEach(flags) { flag in
                            HStack {
                                Text(flag.title)
                                    .lineLimit(1)
                                Spacer()
                                Text(MoneyFormatting.currencyString(flag.tax))
                                    .monospacedDigit()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if summary.resaleFlags.count > flagPreviewLimit {
                            Button(showAllFlags ? "Show less" : "Show more") {
                                withAnimation(.snappy(duration: 0.28)) {
                                    showAllFlags.toggle()
                                }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DashboardCardBackground())
    }

    private func taxTrackerRow(title: String, caption: String, amount: Decimal) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(MoneyFormatting.currencyString(amount))
                .font(.subheadline)
                .monospacedDigit()
        }
    }
}

struct WalletSummaryRow: View {
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let icon: String
    let iconColor: Color
    let title: String
    let amount: Decimal
    let appeared: Bool
    let onTap: () -> Void
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(iconColor)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(iconColor.opacity(0.15)))
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(ActivityMoneyFormat.string(usd: amount, bitcoin: bitcoinPriceService))
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .opacity(appeared ? 1 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Credit Card Spending Row (with tap to toggle)

struct CreditCardSpendingRow: View {
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let icon: String
    let iconColor: Color
    let title: String
    let amount: Decimal
    let appeared: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(iconColor)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(iconColor.opacity(0.15)))
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            Text(ActivityMoneyFormat.string(usd: amount, bitcoin: bitcoinPriceService))
                .font(.system(.body, design: .rounded, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .opacity(appeared ? 1 : 0)
    }
}

struct WalletCategorySection: View {
    private struct PayeeCategoryRemoval: Identifiable {
        let id = UUID()
        let title: String
        let category: String
        let count: Int
    }

    let items: [(name: String, amount: Decimal)]
    let appeared: Bool
    @Binding var expandedCategories: Set<String>
    let onCategoryTap: (String) -> Void
    let onTransactionTap: (LedgerEntry) -> Void
    let period: ReportsViewModel.WalletPeriod
    var anchorDate: Date? = nil
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var accountViewModel: AccountViewModel
    
    // Sort by amount; keep the top 8 categories, then flip order when sorting low to high.
    private var sortedItems: [(name: String, amount: Decimal)] {
        let top = Array(items.sorted { $0.amount > $1.amount }.prefix(8))
        return reportsViewModel.categorySortDescending ? top : top.reversed()
    }
    @State private var showingPieChart = false
    @State private var pieChartScale: CGFloat = 1.0
    @State private var pieChartRotation: Double = 0
    @State private var pieChartOpacity: Double = 1.0
    @State private var categoryListOffset: CGFloat = 0
    @State private var categoryListOpacity: Double = 1.0
    @State private var legendOffset: CGFloat = 0
    @State private var legendOpacity: Double = 1.0
    @State private var expandedPayeeGroups: Set<String> = []
    @State private var fullyShownCategories: Set<String> = []
    @State private var pendingCategoryRemoval: PayeeCategoryRemoval?
    private let payeePreviewLimit = 8
    private let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.maximumFractionDigits = 2
        return f
    }()
    
    private var totalSpending: Decimal {
        sortedItems.reduce(0) { $0 + $1.amount }
    }

    private func colorForCategory(_ name: String) -> Color {
        CategoryStyle.color(for: name)
    }

    private var itemColors: [Color] {
        sortedItems.prefix(8).map { CategoryStyle.color(for: $0.name) }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Category")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            reportsViewModel.setCategorySortDescending(!reportsViewModel.categorySortDescending)
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        reportsViewModel.categorySortDescending
                            ? "Sorted high to low"
                            : "Sorted low to high"
                    )
                    .accessibilityHint("Toggle category sort order")
                    Button {
                        if showingPieChart {
                            // Closing animation - reverse of opening
                            // First, animate legend out (down)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                legendOffset = 200
                                legendOpacity = 0
                            }
                            // Then animate pie chart out (scale down, rotate, fade)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                                    pieChartScale = 0.1
                                    pieChartRotation = -360
                                    pieChartOpacity = 0
                                }
                            }
                            // Then animate category list back in (up from bottom)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                showingPieChart = false
                                // Reset pie chart state for next opening
                                pieChartScale = 1.0
                                pieChartRotation = 0
                                pieChartOpacity = 1.0
                                legendOffset = 0
                                legendOpacity = 1.0
                                // Animate category list back up from bottom
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                    categoryListOffset = 0
                                    categoryListOpacity = 1.0
                                }
                            }
                        } else {
                            // Opening animation
                            // First, animate category list out (down)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                categoryListOffset = 200
                                categoryListOpacity = 0
                            }
                            // Then show pie chart and animate it in from its final position
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                showingPieChart = true
                                // Start from small scale and rotated
                                pieChartScale = 0.1
                                pieChartRotation = 360
                                pieChartOpacity = 0
                                legendOffset = 200
                                legendOpacity = 0
                                // Animate pie chart to final position (scale 1, rotation 0)
                                withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) {
                                    pieChartScale = 1.0
                                    pieChartRotation = 0
                                    pieChartOpacity = 1.0
                                }
                                // Animate legend in (up from bottom) with slight delay
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                        legendOffset = 0
                                        legendOpacity = 1.0
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: showingPieChart ? "xmark.circle.fill" : "chart.pie.fill")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .symbolEffect(.bounce, value: showingPieChart)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
                
                if showingPieChart {
                    VStack(spacing: 12) {
                        // Pie chart with its own animations
                        CategoryPieChart(
                            items: sortedItems,
                            colors: itemColors,
                            appeared: appeared
                        )
                        .scaleEffect(pieChartScale)
                        .rotationEffect(.degrees(pieChartRotation))
                        .opacity(pieChartOpacity)
                        
                        // Legend with separate animations
                        CategoryPieChartLegend(
                            items: sortedItems,
                            colors: itemColors,
                            legendOffset: legendOffset,
                            legendOpacity: legendOpacity
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(sortedItems.prefix(8).enumerated()), id: \.offset) { i, item in
                            let isExpanded = expandedCategories.contains(item.name)
                            
                            VStack(spacing: 0) {
                                // Category row - tappable to expand/collapse
                                Button {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                        if expandedCategories.contains(item.name) {
                                            expandedCategories.remove(item.name)
                                        } else {
                                            expandedCategories.insert(item.name)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: CategoryStyle.icon(for: item.name))
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(colorForCategory(item.name))
                                            .frame(width: 32, height: 32)
                                            .background(RoundedRectangle(cornerRadius: 8).fill(colorForCategory(item.name).opacity(0.15)))
                                        Text(item.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        Text(ActivityMoneyFormat.string(usd: item.amount, bitcoin: bitcoinPriceService))
                                            .font(.system(.body, design: .rounded, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .layoutPriority(1)
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .opacity(appeared ? 1 : 0)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                
                                // Payee groups — singles open the editor; repeats expand in place.
                                if isExpanded {
                                    let groups = reportsViewModel.payeeGroupsForCategory(
                                        item.name,
                                        period: period,
                                        date: anchorDate
                                    )
                                    VStack(spacing: 0) {
                                        if groups.isEmpty {
                                            Text("No transactions")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.vertical, 8)
                                        } else {
                                            let visibleGroups = fullyShownCategories.contains(item.name)
                                                ? groups
                                                : Array(groups.prefix(payeePreviewLimit))
                                            ForEach(Array(visibleGroups.enumerated()), id: \.element.id) { index, group in
                                                if index > 0 {
                                                    Divider()
                                                }
                                                payeeGroupBlock(group, category: item.name)
                                            }
                                            if groups.count > payeePreviewLimit {
                                                Button(fullyShownCategories.contains(item.name) ? "Show less" : "Show more") {
                                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                                        if fullyShownCategories.contains(item.name) {
                                                            fullyShownCategories.remove(item.name)
                                                        } else {
                                                            fullyShownCategories.insert(item.name)
                                                        }
                                                    }
                                                }
                                                .font(.caption.weight(.semibold))
                                                .padding(.vertical, 8)
                                            }
                                        }
                                    }
                                    .padding(.leading, 60)
                                    .padding(.trailing, 16)
                                    .padding(.bottom, 6)
                                    .clipped()
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.95)))
                            
                            if i < sortedItems.count - 1 {
                                Divider()
                                    .padding(.leading, 60)
                                    .padding(.trailing, 16)
                            }
                        }
                    }
                    .offset(y: categoryListOffset)
                    .opacity(categoryListOpacity)
                }
            }
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background(DashboardCardBackground())
            .confirmationDialog(
                "Remove Category",
                isPresented: Binding(
                    get: { pendingCategoryRemoval != nil },
                    set: { if !$0 { pendingCategoryRemoval = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingCategoryRemoval
            ) { removal in
                Button(
                    removal.count == 1
                        ? "Remove from this transaction"
                        : "Remove from \(removal.count) transactions",
                    role: .destructive
                ) {
                    confirmCategoryRemoval(removal)
                }
            } message: { removal in
                if removal.count == 1 {
                    Text("This removes “\(removal.category)” from “\(removal.title)”.")
                } else {
                    Text("This removes “\(removal.category)” from every “\(removal.title)” transaction, not just this period.")
                }
            }
    }

    @ViewBuilder
    private func payeeGroupBlock(_ group: ReportsViewModel.CategoryPayeeGroup, category: String) -> some View {
        if group.isSingleton, let entry = group.entries.first {
            CategoryTransactionRow(
                entry: entry,
                category: category,
                onEdit: { onTransactionTap(entry) },
                onDelete: {},
                showsSwipeActions: false
            )
            .padding(.vertical, 8)
            .contextMenu { removeCategoryMenu(title: group.title, category: category) }
        } else {
            let expansionID = payeeExpansionID(category: category, groupID: group.id)
            let isPayeeExpanded = expandedPayeeGroups.contains(expansionID)
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    if isPayeeExpanded {
                        expandedPayeeGroups.remove(expansionID)
                    } else {
                        expandedPayeeGroups.insert(expansionID)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(group.entries.count) transactions")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(ActivityMoneyFormat.string(usd: group.amount, bitcoin: bitcoinPriceService))
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Image(systemName: isPayeeExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { removeCategoryMenu(title: group.title, category: category) }

            if isPayeeExpanded {
                VStack(spacing: 0) {
                    ForEach(group.entries, id: \.objectID) { entry in
                        Divider()
                        CategoryTransactionRow(
                            entry: entry,
                            category: category,
                            onEdit: { onTransactionTap(entry) },
                            onDelete: {},
                            showsSwipeActions: false
                        )
                        .padding(.vertical, 8)
                    }
                }
                .padding(.leading, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private func removeCategoryMenu(title: String, category: String) -> some View {
        if category != "Digital Wallet Fees" {
            Button("Remove Category", role: .destructive) {
                requestCategoryRemoval(title: title, category: category)
            }
        }
    }

    private func payeeExpansionID(category: String, groupID: String) -> String {
        "\(category)\u{1e}\(groupID)"
    }

    private func requestCategoryRemoval(title: String, category: String) {
        let count = accountViewModel.countEntries(withTitle: title, category: category)
        pendingCategoryRemoval = PayeeCategoryRemoval(
            title: title,
            category: category,
            count: max(count, 1)
        )
    }

    private func confirmCategoryRemoval(_ removal: PayeeCategoryRemoval) {
        _ = accountViewModel.bulkSetCategory(
            nil,
            forTitle: removal.title,
            matchingCategory: removal.category
        )
        reportsViewModel.refresh()
        expandedPayeeGroups.remove(payeeExpansionID(category: removal.category, groupID: CategoryPayeeGrouping.key(for: removal.title)))
    }
}

struct CategoryPieChart: View {
    let items: [(name: String, amount: Decimal)]
    let colors: [Color] // Keep for pie chart segments
    let appeared: Bool
    @State private var segmentAppeared: [Bool] = []
    
    private var totalAmount: Decimal {
        items.reduce(0) { $0 + $1.amount }
    }
    
    var body: some View {
        Chart {
            ForEach(Array(items.prefix(8).enumerated()), id: \.offset) { i, item in
                let isVisible = i < segmentAppeared.count && segmentAppeared[i]
                SectorMark(
                    angle: .value("Amount", isVisible ? item.amount : 0),
                    innerRadius: .ratio(0.5),
                    angularInset: 2
                )
                .foregroundStyle(colors[i % colors.count])
                .opacity(isVisible ? 1 : 0)
            }
        }
        .frame(height: 200)
        .onAppear {
            let itemCount = min(8, items.count)
            segmentAppeared = Array(repeating: false, count: itemCount)
            
            // Animate each segment with a staggered delay
            for i in 0..<itemCount {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.7).delay(0.1 + Double(i) * 0.08)) {
                    segmentAppeared[i] = true
                }
            }
        }
        .onDisappear {
            segmentAppeared = []
        }
    }
}

struct CategoryPieChartLegend: View {
    let items: [(name: String, amount: Decimal)]
    let colors: [Color]
    let legendOffset: CGFloat
    let legendOpacity: Double
    @State private var segmentAppeared: [Bool] = []
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.prefix(8).enumerated()), id: \.offset) { i, item in
                let isVisible = i < segmentAppeared.count && segmentAppeared[i]
                HStack(spacing: 8) {
                    Circle()
                        .fill(colors[i % colors.count])
                        .frame(width: 12, height: 12)
                    Text(item.name)
                        .font(.caption)
                    Spacer()
                }
                .opacity(isVisible ? legendOpacity : 0)
                .offset(x: isVisible ? 0 : -20, y: legendOffset)
                .allowsHitTesting(false)
            }
        }
        .onAppear {
            let itemCount = min(8, items.count)
            segmentAppeared = Array(repeating: false, count: itemCount)
            
            // Animate each legend item with a staggered delay
            for i in 0..<itemCount {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.7).delay(0.1 + Double(i) * 0.08)) {
                    segmentAppeared[i] = true
                }
            }
        }
        .onDisappear {
            segmentAppeared = []
        }
    }
}

struct WalletCategoryRow: View {
    let icon: String
    let color: Color
    let name: String
    let amount: Decimal
    let previousAmount: Decimal
    let formatter: NumberFormatter
    let appeared: Bool
    let onTap: () -> Void
    
    private var trendIndicator: (icon: String, color: Color)? {
        guard previousAmount > 0 else { return nil }
        let change = amount - previousAmount
        let percentChange = abs(change / previousAmount)
        
        // Only show if change is significant (>5%)
        guard percentChange > 0.05 else { return nil }
        
        if change > 0 {
            return ("arrow.up", .red)
        } else {
            return ("arrow.down", .green)
        }
    }
    
    private var trendText: String? {
        guard previousAmount > 0 else { return nil }
        let change = amount - previousAmount
        let percentChange = abs(change / previousAmount)
        
        guard percentChange > 0.05 else { return nil }
        
        let percentValue = (percentChange * Decimal(100)) as NSDecimalNumber
        let percent = Int(percentValue.doubleValue.rounded())
        if change > 0 {
            return "+\(percent)%"
        } else {
            return "-\(percent)%"
        }
    }
    
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .foregroundStyle(color)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.15)))
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(formatter.string(from: amount as NSDecimalNumber) ?? "$0")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if let trend = trendIndicator {
                            Image(systemName: trend.icon)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(trend.color)
                        }
                    }
                    if let trend = trendText, let indicator = trendIndicator {
                        Text(trend)
                            .font(.caption2)
                            .foregroundStyle(indicator.color.opacity(0.8))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .opacity(appeared ? 1 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Category Transactions View

struct CategoryTransactionsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var categoryManager: CategoryManager
    
    let category: String
    let period: ReportsViewModel.WalletPeriod
    
    @State private var entries: [LedgerEntry] = []
    @State private var ledgerEntryToEdit: LedgerEntry?
    @State private var ledgerEntryToDelete: LedgerEntry?
    @State private var showLedgerDeleteAlert = false

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No Transactions",
                        systemImage: "list.bullet",
                        description: Text("No transactions found for \(category) in this period.")
                    )
                } else {
                    ForEach(entries, id: \.objectID) { entry in
                        CategoryTransactionRow(
                            entry: entry,
                            category: category,
                            onEdit: {
                                ledgerEntryToEdit = entry
                            },
                            onDelete: {
                                ledgerEntryToDelete = entry
                                showLedgerDeleteAlert = true
                            }
                        )
                        .padding(.vertical, 4)
                        .listRowBackground(Color(.secondarySystemGroupedBackground))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DashboardBackground())
            .navigationTitle(category)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
            }
            .sheet(item: Binding(
                get: { ledgerEntryToEdit.map { LedgerEntrySheetItem($0) } },
                set: { ledgerEntryToEdit = $0?.entry }
            ), onDismiss: {
                loadEntries()
            }) { item in
                TransactionEditorSheet(entry: item.entry)
                    .environmentObject(accountViewModel)
                    .environmentObject(bitcoinPriceService)
                    .environmentObject(categoryManager)
            }
            .alert("Delete Entry", isPresented: $showLedgerDeleteAlert, presenting: ledgerEntryToDelete) { entry in
                Button("Delete", role: .destructive) {
                    accountViewModel.deleteLedgerEntry(entry)
                    loadEntries()
                }
                Button("Cancel", role: .cancel) { }
            } message: { _ in
                Text("This will remove the ledger entry permanently.")
            }
            .onAppear {
                loadEntries()
            }
        }
    }
    
    private func loadEntries() {
        if category == "Income" {
            entries = reportsViewModel.fetchIncomeEntries(period: period)
        } else if category == "Digital Wallet Fees" {
            entries = reportsViewModel.fetchFeeEntries(period: period)
        } else {
            entries = reportsViewModel.fetchEntriesByCategory(category, period: period)
        }
    }
}


struct CategoryTransactionRow: View {
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let entry: LedgerEntry
    let category: String
    let onEdit: () -> Void
    let onDelete: () -> Void
    var showsSwipeActions: Bool = true

    private var usdAmount: Decimal {
        guard let account = entry.account else { return .zero }

        if category == "Digital Wallet Fees" {
            if entry.feeAmountDecimal > 0 { return entry.feeAmountDecimal }
            let fromNotes = FeeParsing.feeFromNotes(entry.notes)
            if fromNotes > 0 { return fromNotes }
            guard account.feePercentageDecimal > 0 else { return .zero }

            let transactionAmount = abs(entry.reportUSDAmount(
                account: account,
                liveBTCPrice: bitcoinPriceService.btcToUsdRate
            ))
            return transactionAmount * (account.feePercentageDecimal / 100)
        }

        return entry.reportUSDAmount(account: account, liveBTCPrice: bitcoinPriceService.btcToUsdRate)
    }

    private var amountColor: Color {
        if category == "Income" { return .green }
        if category == "Digital Wallet Fees" { return .orange }
        return usdAmount < 0 ? .red : .green
    }

    var body: some View {
        if showsSwipeActions {
            rowButton
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete", systemImage: "trash")
                    }
                }
        } else {
            rowButton
        }
    }

    private var subtitleText: String? {
        var parts: [String] = []
        if let date = entry.date {
            parts.append(RelativeDateFormatter.string(from: date))
        }
        if let name = entry.account?.name, !name.isEmpty {
            parts.append(name)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private var rowButton: some View {
        Button(action: onEdit) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title ?? "Untitled")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitleText {
                        Text(subtitleText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(ActivityMoneyFormat.string(usd: abs(usdAmount), bitcoin: bitcoinPriceService))
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(amountColor)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Category Picker

struct CategoryPicker: View {
    @Binding var selection: String
    let usage: [String: CategoryUsage]
    @EnvironmentObject private var categoryManager: CategoryManager
    @State private var showingAddCategory = false
    @State private var newCategoryName = ""
    @State private var selectionBeforeAdd = ""

    private static let addTag = "__new_category__"

    private var pickerSelected: String {
        selection == Self.addTag ? selectionBeforeAdd : selection
    }

    var body: some View {
        Picker("Category", selection: $selection) {
            Text("None").tag("")
            ForEach(categoryManager.displayCategories(usage: usage, selected: pickerSelected), id: \.self) { category in
                Text(category).tag(category)
            }
            Text("New Category…").tag(Self.addTag)
        }
        .pickerStyle(.menu)
        .onAppear {
            if selection != Self.addTag {
                selectionBeforeAdd = selection
            }
        }
        .onChange(of: selection) { _, newValue in
            if newValue == Self.addTag {
                selection = selectionBeforeAdd
                newCategoryName = ""
                showingAddCategory = true
            } else {
                selectionBeforeAdd = newValue
            }
        }
        .sheet(isPresented: $showingAddCategory) {
            AddCategorySheet(
                categoryName: $newCategoryName,
                onSave: {
                    if let name = categoryManager.addCategory(newCategoryName) {
                        selection = name
                        selectionBeforeAdd = name
                    }
                    showingAddCategory = false
                    newCategoryName = ""
                },
                onCancel: {
                    showingAddCategory = false
                    newCategoryName = ""
                }
            )
        }
    }
}

struct AddCategorySheet: View {
    @Binding var categoryName: String
    let onSave: () -> Void
    let onCancel: () -> Void
    @FocusState private var isTextFieldFocused: Bool
    
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Category Name", text: $categoryName)
                            .focused($isTextFieldFocused)
                            .autocapitalization(.words)
                            .autocorrectionDisabled()
                        if !categoryName.isEmpty {
                            Button {
                                categoryName = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                                    .font(.system(size: 16))
                            }
                        }
                    }
                } header: {
                    Text("Enter a new category name")
                } footer: {
                    Text("This category will be added to your custom categories.")
                }
            }
            .navigationTitle("New Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onCancel()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onSave()
                    }
                    .fontWeight(.semibold)
                    .disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                isTextFieldFocused = true
            }
        }
    }
}

// MARK: - Categorize Imports (Post-Import Bulk Review)

struct CategorizeImportsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var categoryManager: CategoryManager
    @State private var groups: [(title: String, entries: [LedgerEntry])] = []
    @State private var assigned: [String: String] = [:]  // title -> category
    @State private var editingTitle: String?

    var body: some View {
        NavigationStack {
            Group {
                if groups.isEmpty {
                    ContentUnavailableView("All Categorized", systemImage: "checkmark.circle", description: Text("Every transaction has a category."))
                } else {
                    List {
                        Section {
                            Text("\(groups.count) merchant\(groups.count == 1 ? "" : "s") with uncategorized transactions. Tap to assign a category — it applies to all matching transactions.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(groups, id: \.title) { group in
                            let cat = assigned[group.title] ?? ""
                            Button {
                                editingTitle = group.title
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title)
                                            .lineLimit(2)
                                            .foregroundStyle(.primary)
                                        Text("\(group.entries.count) transaction\(group.entries.count == 1 ? "" : "s")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if cat.isEmpty {
                                        Image(systemName: "tag")
                                            .foregroundStyle(.secondary)
                                    } else {
                                        HStack(spacing: 4) {
                                            Image(systemName: CategoryStyle.icon(for: cat))
                                                .foregroundStyle(CategoryStyle.color(for: cat))
                                            Text(cat)
                                                .font(.subheadline)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .popover(isPresented: Binding(
                                get: { editingTitle == group.title },
                                set: { if !$0 { editingTitle = nil } }
                            ), arrowEdge: .trailing) {
                                ImportCategoryPickerPopover(
                                    currentCategory: cat,
                                    usage: accountViewModel.categoryUsage(),
                                    onSelect: { chosen in
                                        assigned[group.title] = chosen
                                        editingTitle = nil
                                    }
                                )
                                .environmentObject(categoryManager)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Categorize Imports")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        applyCategories()
                        dismiss()
                    }
                    .disabled(assigned.values.allSatisfy { $0.isEmpty })
                }
            }
            .onAppear {
                groups = accountViewModel.uncategorizedGroupedByTitle()
                // Pre-fill suggestions
                for group in groups {
                    let suggestion = accountViewModel.suggestedCategory(forTitle: group.title)
                        ?? CategorySuggester.suggest(for: group.title)
                    if !suggestion.isEmpty {
                        assigned[group.title] = suggestion
                    }
                }
            }
        }
    }

    private func applyCategories() {
        for (title, cat) in assigned where !cat.isEmpty {
            _ = accountViewModel.bulkSetCategory(cat, forTitle: title)
        }
    }
}

struct LedgerScopeChip: View {
    @Binding var scope: LedgerScope
    var compact: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var picker: some View {
        Picker("Books", selection: $scope) {
            ForEach(LedgerScope.allCases) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Personal or business")
    }

    var body: some View {
        if compact && !dynamicTypeSize.isAccessibilitySize {
            picker
                .controlSize(.small)
                .frame(maxWidth: 252)
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            picker
        }
    }
}

private struct CreditCardMonthListSheet: Identifiable {
    let id: String
    let title: String
    let lines: [CardMonthLine]
}

struct CreditCardMonthCards: View {
    let reports: [CardMonthReport]
    let onTransaction: (LedgerEntry) -> Void
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var categoryManager: CategoryManager
    @State private var sectionExpanded = false
    @State private var expandedCards: Set<NSManagedObjectID> = []
    @State private var groupByMerchant: Set<NSManagedObjectID> = []
    @State private var seeAll: CreditCardMonthListSheet?
    @State private var editorEntry: LedgerEntrySheetItem?

    private let linePreviewLimit = 5

    private var totalSpent: Decimal { reports.reduce(0) { $0 + $1.spent } }
    private var totalPaid: Decimal { reports.reduce(0) { $0 + $1.paid } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.28)) {
                    sectionExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Credit Cards")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("\(reports.count) card\(reports.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(totalSpent.formatted(.currency(code: "USD")))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Paid \(totalPaid.formatted(.currency(code: "USD")))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(sectionExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Credit Cards")
            .accessibilityValue(sectionExpanded ? "Expanded" : "Collapsed, spent \(totalSpent.formatted(.currency(code: "USD")))")
            .accessibilityHint(sectionExpanded ? "Collapses credit card details" : "Expands credit card details")

            if sectionExpanded {
                ForEach(reports) { report in
                    cardBlock(report)
                    if report.id != reports.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DashboardCardBackground())
        .sheet(item: $seeAll) { item in
            NavigationStack {
                List {
                    ForEach(item.lines) { line in
                        Button {
                            editorEntry = LedgerEntrySheetItem(line.entry)
                        } label: {
                            HStack {
                                Text(line.title)
                                Spacer()
                                Text(line.amount.formatted(.currency(code: "USD")))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            seeAll = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("Close")
                    }
                }
                .sheet(item: $editorEntry) { editor in
                    TransactionEditorSheet(entry: editor.entry)
                        .environmentObject(accountViewModel)
                        .environmentObject(bitcoinPriceService)
                        .environmentObject(categoryManager)
                }
            }
        }
    }

    @ViewBuilder
    private func cardBlock(_ report: CardMonthReport) -> some View {
        let isExpanded = expandedCards.contains(report.id)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.28)) {
                    if isExpanded {
                        expandedCards.remove(report.id)
                    } else {
                        expandedCards.insert(report.id)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(report.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(report.netLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(report.spent.formatted(.currency(code: "USD")))
                            .font(.subheadline.weight(.semibold))
                        Text("Paid \(report.paid.formatted(.currency(code: "USD")))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                labeled("Spending", amount: report.spent)
                if !report.purchases.isEmpty {
                    Picker("Group", selection: merchantBinding(report.id)) {
                        Text("Category").tag(false)
                        Text("Merchant").tag(true)
                    }
                    .pickerStyle(.segmented)
                    let groups = groupByMerchant.contains(report.id) ? report.byMerchant : report.byCategory
                    ForEach(groups, id: \.name) { group in
                        HStack {
                            Text(group.name)
                            Spacer()
                            Text(group.amount.formatted(.currency(code: "USD")))
                                .foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                    transactionPreview(
                        lines: report.purchases,
                        listID: "\(report.id)-spend",
                        seeAllTitle: "\(report.title) spending"
                    )
                }
                labeled("Payments", amount: report.paid)
                if !report.payments.isEmpty {
                    transactionPreview(
                        lines: report.payments,
                        listID: "\(report.id)-pay",
                        seeAllTitle: "\(report.title) payments"
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func transactionPreview(lines: [CardMonthLine], listID: String, seeAllTitle: String) -> some View {
        ForEach(Array(lines.prefix(linePreviewLimit))) { line in
            Button {
                onTransaction(line.entry)
            } label: {
                HStack {
                    Text(line.title)
                    Spacer()
                    Text(line.amount.formatted(.currency(code: "USD")))
                }
                .font(.caption)
            }
            .buttonStyle(.plain)
        }
        if lines.count > linePreviewLimit {
            Button("See all \(lines.count)") {
                seeAll = CreditCardMonthListSheet(id: listID, title: seeAllTitle, lines: lines)
            }
            .font(.caption.weight(.semibold))
        }
    }

    private func labeled(_ title: String, amount: Decimal) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(amount.formatted(.currency(code: "USD")))
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }

    private func merchantBinding(_ id: NSManagedObjectID) -> Binding<Bool> {
        Binding(
            get: { groupByMerchant.contains(id) },
            set: { isMerchant in
                if isMerchant { groupByMerchant.insert(id) } else { groupByMerchant.remove(id) }
            }
        )
    }
}

