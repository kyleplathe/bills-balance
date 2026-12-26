//
//  ReportsViewModel.swift
//  BillsAndBalance
//
//  Aggregates ledger data for monthly reports and year‑wrap.
//

import Foundation
import CoreData

// MARK: - Report Data Types

struct MonthlyReportData {
    var income: Decimal
    var expenses: Decimal
    var digitalWalletFees: Decimal
    var byCategory: [(name: String, amount: Decimal)]
    var trendMonths: [(month: Date, income: Decimal, expenses: Decimal)]
    /// Five weeks of spending within the month (1–7, 8–14, 15–21, 22–28, 29–end), for Activity bars.
    var weeklyBreakdown: [Decimal]
    var month: Date
}

struct YearWrapData {
    var year: Int
    var income: Decimal
    var expenses: Decimal
    var digitalWalletFees: Decimal
    var savingsRate: Decimal? // (income - expenses) / income, nil if no income
    var byCategory: [(name: String, amount: Decimal)]
    var monthlyBreakdown: [(month: Date, income: Decimal, expenses: Decimal, fees: Decimal)]
}

struct WeeklyReportData {
    var weekStart: Date
    var income: Decimal
    var expenses: Decimal
    var digitalWalletFees: Decimal
    var byCategory: [(name: String, amount: Decimal)]
    var dailyBreakdown: [(day: Date, expenses: Decimal)]
}

/// Self-contained Activity page for one week/month/year, used for Apple Card-style adjacent peek.
struct SalesTaxResaleFlag: Identifiable, Equatable {
    let id: String
    let title: String
    let tax: Decimal
}

/// Sales tax already included in spending, split by personal and business.
struct SalesTaxPaidSummary: Equatable {
    var personal: Decimal = 0
    var business: Decimal = 0
    var resaleFlags: [SalesTaxResaleFlag] = []

    var total: Decimal { personal + business }
    var isEmpty: Bool { total == 0 && resaleFlags.isEmpty }
}

struct ActivityPeriodSnapshot {
    let period: ReportsViewModel.WalletPeriod
    let anchorDate: Date
    let title: String
    let income: Decimal
    let expenses: Decimal
    let digitalWalletFees: Decimal
    let previousComparableSpending: Decimal?
    let isCurrentPeriodInProgress: Bool
    let creditCardSpending: Decimal
    let byCategory: [(name: String, amount: Decimal)]
    let salesTaxPaid: SalesTaxPaidSummary

    var totalSpending: Decimal { expenses + digitalWalletFees }
    var hasActivity: Bool {
        income != 0 || expenses != 0 || digitalWalletFees != 0 || !byCategory.isEmpty
    }
}

struct UsdBtcMonthPoint: Identifiable {
    var month: Date
    var usdExpenses: Decimal
    var btcAtTime: Decimal
    var btcValueNow: Decimal
    /// Sats-to-pay that month (USD ÷ historical BTC-USD).
    var btcAmount: Decimal
    var avgBtcPrice: Decimal
    /// True when no ledger payment matched this month.
    var isEstimate: Bool
    var id: Date { month }
}

struct UsdBtcBillSeries: Identifiable {
    var name: String
    var months: [UsdBtcMonthPoint]
    var totalUsd: Decimal
    var totalBtcAtTime: Decimal
    var totalBtcValueNow: Decimal
    var id: String { name }
}

/// USD vs Bitcoin for dollar bills marked paid with both USD and BTC.
struct UsdBtcReportData {
    var months: [UsdBtcMonthPoint]
    var bills: [UsdBtcBillSeries]
    var totalUsd: Decimal
    var totalBtcAtTime: Decimal
    var totalBtcValueNow: Decimal
    var monthsBack: Int
    var trackedBillNames: [String]
    var estimatedMonths: Int
    var actualMonths: Int
}

/// Expense report: date range, optional account filter, list of expenses + by-category summary.
struct ExpenseReportRow: Identifiable {
    let id: UUID
    let date: Date
    let title: String
    let amount: Decimal
    let category: String
    let accountName: String
}

struct ExpenseReportData {
    var start: Date
    var end: Date
    var accountId: UUID?
    var rows: [ExpenseReportRow]
    var byCategory: [(name: String, amount: Decimal)]
    var total: Decimal
}

struct TaxExpenseRow: Identifiable {
    let id: UUID
    let objectID: NSManagedObjectID
    let date: Date
    let title: String
    let merchant: String
    let amount: Decimal
    let deductible: Decimal
    let category: String
    let accountName: String
    let receiptNote: String
    let section: String
}

struct TaxCategorySection: Identifiable {
    var id: String { name }
    let name: String
    let gross: Decimal
    let deductible: Decimal
    let rows: [TaxExpenseRow]
}

struct TaxSalesTaxResaleRow: Identifiable {
    var id: NSManagedObjectID { objectID }
    let objectID: NSManagedObjectID
    let date: Date
    let title: String
    let accountName: String
    let tax: Decimal
}

struct TaxExpenseReport {
    let year: Int
    let scheduleC: [TaxCategorySection]
    let untagged: [TaxExpenseRow]
    let ownerPaid: [TaxCategorySection]
    let grossIncome: Decimal
    let incomeRows: [TaxExpenseRow]
    let salesTaxQuarters: [Decimal]
    let salesTaxResaleRows: [TaxSalesTaxResaleRow]

    var untaggedCount: Int { untagged.count }
    var untaggedTotal: Decimal { untagged.reduce(0) { $0 + $1.amount } }
    var deductibleTotal: Decimal {
        scheduleC.reduce(0) { $0 + $1.deductible } + ownerPaid.reduce(0) { $0 + $1.deductible }
    }
    var netProfit: Decimal { grossIncome - deductibleTotal - untaggedTotal }
    var salesTaxTotal: Decimal { salesTaxQuarters.reduce(0, +) }
}

struct CardMonthLine: Identifiable {
    let id: NSManagedObjectID
    let entry: LedgerEntry
    let amount: Decimal
    let title: String
}

struct CardMonthReport: Identifiable {
    let id: NSManagedObjectID
    let title: String
    let spent: Decimal
    let paid: Decimal
    let netLabel: String
    let byCategory: [(name: String, amount: Decimal)]
    let byMerchant: [(name: String, amount: Decimal)]
    let purchases: [CardMonthLine]
    let payments: [CardMonthLine]
}

// MARK: - Helpers

private func isDigitalWallet(_ account: Account?) -> Bool {
    guard let account = account else { return false }
    return (account.type ?? "").lowercased() == "digital wallet"
}

/// Settled (reconciled) amounts must never move with the live BTC price.
/// Pending BTC rows without a frozen USD/price may still estimate using the live rate.
private func reportUSDAmount(for entry: LedgerEntry, account: Account, btcService: BitcoinPriceService) -> Decimal {
    entry.reportUSDAmount(account: account, liveBTCPrice: btcService.btcToUsdRate)
}

// MARK: - Digital Wallet Fee Calculation

/// Fee attributed to a digital-wallet (or transfer) debit. Prefer stored feeAmount / notes.
private func calculateDigitalWalletFee(for entry: LedgerEntry, account: Account, btcService: BitcoinPriceService) -> Decimal {
    if entry.feeAmountDecimal > 0 {
        return entry.feeAmountDecimal
    }

    let fromNotes = FeeParsing.feeFromNotes(entry.notes)
    if fromNotes > 0 {
        return fromNotes
    }

    guard isDigitalWallet(account), account.feePercentageDecimal > 0 else { return 0 }
    let transactionAmount = abs(reportUSDAmount(for: entry, account: account, btcService: btcService))
    // Percentage is of principal; when fee was baked into USD, reverse it.
    let rate = account.feePercentageDecimal / 100
    guard rate > 0, rate < 1 else {
        return transactionAmount * rate
    }
    let principal = transactionAmount / (1 + rate)
    return transactionAmount - principal
}

/// Splits a debit into principal, sales tax, and fee without double-counting in totals.
private func spendingParts(for entry: LedgerEntry, account: Account, btcService: BitcoinPriceService) -> (principal: Decimal, salesTax: Decimal, fee: Decimal) {
    let raw = abs(reportUSDAmount(for: entry, account: account, btcService: btcService))
    let fee = calculateDigitalWalletFee(for: entry, account: account, btcService: btcService)
    let tax = entry.countedSalesTax
    // The tax column is included in the entry amount. Notes are only a fallback while the column is unknown.
    let attributed = min(raw, fee + tax)
    let principal = max(0, raw - attributed)
    return (principal, min(tax, raw), min(fee, max(0, raw - min(tax, raw))))
}

// MARK: - ReportsViewModel

@MainActor
final class ReportsViewModel: ObservableObject {
    enum WalletPeriod: String, CaseIterable {
        case week = "Week"
        case month = "Month"
        case year = "Year"
    }
    
    enum CreditCardViewMode: String, CaseIterable {
        case payments = "Payments"
        case transactions = "Transactions"
    }

    private static let lastPeriodKey = "ReportsLastWalletPeriod"
    private static let lastCreditCardViewModeKey = "ReportsLastCreditCardViewMode"
    private static let categorySortDescendingKey = "ReportsCategorySortDescending"
    private static let usdBtcMonthsBackKey = "ReportsUsdBtcMonthsBack"
    private static let usdBtcExcludedBillsKey = "ReportsUsdBtcExcludedBills"
    private static let usdBtcBillOrderKey = "ReportsUsdBtcBillOrder"

    @Published var monthlyReport: MonthlyReportData?
    @Published var yearWrapReport: YearWrapData?
    @Published var weeklyReport: WeeklyReportData?
    @Published var usdBtcReport: UsdBtcReportData?
    @Published var currentPeriodSnapshot: ActivityPeriodSnapshot?
    @Published var previousPeriodSnapshot: ActivityPeriodSnapshot?
    @Published var nextPeriodSnapshot: ActivityPeriodSnapshot?
    @Published var selectedMonth: Date = Date()
    @Published var selectedYear: Int = Calendar.current.component(.year, from: Date())
    @Published var selectedWeekStart: Date = Date()
    @Published var lastUsedWalletPeriod: WalletPeriod = .month
    @Published var creditCardViewMode: CreditCardViewMode = .transactions
    @Published var categorySortDescending: Bool = true
    /// Number of months to include in USD vs BTC report (1Y / 3Y / 5Y / Max).
    @Published var usdBtcMonthsBack: Int = BillBtcBacktest.LookbackPreset.default.rawValue
    @Published var usdBtcExcludedBillNames: Set<String> = []
    @Published var usdBtcAvailableBillNames: [String] = []
    @Published var usdBtcBillOrder: [String] = []
    @Published var usdBtcEasterEggEligible: Bool = false
    @Published var usdBtcIsLoading = false
    @Published var isLoading = false
    @Published var errorMessage: String?

    @Published var expenseReport: ExpenseReportData?
    @Published var expenseReportStart: Date = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @Published var expenseReportEnd: Date = Date()
    @Published var expenseReportAccountId: UUID?
    @Published var ledgerScope: LedgerScope = .all
    @Published var taxYear: Int = Calendar.current.component(.year, from: Date())
    @Published var taxReport: TaxExpenseReport?

    private let context: NSManagedObjectContext
    private let bitcoinPriceService: BitcoinPriceService
    private let calendar = Calendar.current
    private var creditCardManager: CreditCardManager?
    private var cloudSyncObserver: NSObjectProtocol?
    private var ledgerObserver: NSObjectProtocol?
    /// Set while a cache fill is fetching so that fetch does not invalidate itself.
    private nonisolated(unsafe) var isRefreshingActivityCache = false
    private var activityIsVisible = false
    private var spendingByKey: [ActivityDisplayKey: Decimal] = [:]
    private var breakdownByKey: [ActivityDisplayKey: ActivityCategoryBreakdown] = [:]
    private var activityDayStarts: Set<Date>?
    private var balanceCacheKey: ActivityDisplayKey?
    private(set) var balancePeriodSpending: Decimal = 0
    private(set) var balanceCategoryBreakdown: ActivityCategoryBreakdown = []
    /// Bumped when ledger data changes so Balance redraws and refills the activity cache.
    @Published private(set) var activityDisplayRevision = 0

    init(context: NSManagedObjectContext, bitcoinPriceService: BitcoinPriceService, creditCardManager: CreditCardManager? = nil) {
        self.context = context
        self.bitcoinPriceService = bitcoinPriceService
        self.creditCardManager = creditCardManager
        if let raw = UserDefaults.standard.string(forKey: Self.lastPeriodKey),
           let p = WalletPeriod(rawValue: raw) {
            lastUsedWalletPeriod = p
        }
        if let raw = UserDefaults.standard.string(forKey: Self.lastCreditCardViewModeKey),
           let mode = CreditCardViewMode(rawValue: raw) {
            creditCardViewMode = mode
        }
        if UserDefaults.standard.object(forKey: Self.categorySortDescendingKey) != nil {
            categorySortDescending = UserDefaults.standard.bool(forKey: Self.categorySortDescendingKey)
        }
        let storedMonths = UserDefaults.standard.integer(forKey: Self.usdBtcMonthsBackKey)
        if storedMonths >= 12 {
            let snapped = BillBtcBacktest.LookbackPreset.fromStoredMonths(storedMonths).rawValue
            usdBtcMonthsBack = snapped
            if snapped != storedMonths {
                UserDefaults.standard.set(snapped, forKey: Self.usdBtcMonthsBackKey)
            }
        }
        if let storedBills = UserDefaults.standard.array(forKey: Self.usdBtcExcludedBillsKey) as? [String] {
            usdBtcExcludedBillNames = Set(storedBills)
        }
        if let storedOrder = UserDefaults.standard.array(forKey: Self.usdBtcBillOrderKey) as? [String] {
            usdBtcBillOrder = storedOrder
        }
        observeCloudSync()
        observeLedgerChanges()
    }

    deinit {
        if let cloudSyncObserver {
            NotificationCenter.default.removeObserver(cloudSyncObserver)
        }
        if let ledgerObserver {
            NotificationCenter.default.removeObserver(ledgerObserver)
        }
    }

    private func observeCloudSync() {
        cloudSyncObserver = NotificationCenter.default.addObserver(
            forName: .cloudSyncDidApplyRemoteChanges,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reloadAfterCloudSync()
            }
        }
    }

    private func observeLedgerChanges() {
        ledgerObserver = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextObjectsDidChange,
            object: context,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard !self.isRefreshingActivityCache else { return }
            guard Self.notificationAffectsLedger(note) else { return }
            Task { @MainActor in
                self.invalidateDisplayedActivityCache()
            }
        }
    }

    private nonisolated static func notificationAffectsLedger(_ note: Notification) -> Bool {
        let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey]
        for key in keys {
            guard let objects = note.userInfo?[key] as? Set<NSManagedObject> else { continue }
            if objects.contains(where: { $0.entity.name == "LedgerEntry" || $0.entity.name == "Account" }) {
                return true
            }
        }
        return false
    }

    typealias ActivityCategoryBreakdown = [(period: String, categories: [(name: String, amount: Decimal)])]

    private struct ActivityDisplayKey: Hashable {
        let period: String
        let anchor: TimeInterval
        let scope: String
        let rateCents: Int
    }

    private func activityDisplayKey(period: WalletPeriod, date: Date) -> ActivityDisplayKey {
        let anchor = periodBounds(for: period, date: date).0.timeIntervalSinceReferenceDate
        let rate = (bitcoinPriceService.btcToUsdRate as NSDecimalNumber).doubleValue
        return ActivityDisplayKey(
            period: period.rawValue,
            anchor: anchor,
            scope: ledgerScope.rawValue,
            rateCents: Int((rate * 100).rounded())
        )
    }

    private func invalidateDisplayedActivityCache() {
        spendingByKey.removeAll()
        breakdownByKey.removeAll()
        activityDayStarts = nil
        balanceCacheKey = nil
        activityDisplayRevision &+= 1
    }

    private var hasLoadedActivityReport: Bool {
        monthlyReport != nil || weeklyReport != nil || yearWrapReport != nil
    }

    private func loadVisibleActivityPeriod() {
        switch lastUsedWalletPeriod {
        case .week:
            loadWeekReport()
        case .month:
            loadMonthlyReport()
        case .year:
            loadYearWrapReport()
        }
    }

    /// Reloads Activity when it is already on screen. Skips the first load so a background sync does not blank the report.
    func reloadAfterCloudSync() {
        invalidateDisplayedActivityCache()
        guard hasLoadedActivityReport else { return }
        refresh()
    }

    func setActivityVisible(_ isVisible: Bool) {
        activityIsVisible = isVisible
    }

    /// Fills the Balance chip's spending total and compact chart for the current period and scope.
    /// Later calls with the same period, scope, and Bitcoin rate return immediately.
    func ensureBalanceActivityCache() {
        let period = lastUsedWalletPeriod
        let anchor = presentPeriodAnchor()
        let key = activityDisplayKey(period: period, date: anchor)
        guard balanceCacheKey != key else { return }
        isRefreshingActivityCache = true
        defer { isRefreshingActivityCache = false }
        balanceCacheKey = key
        balancePeriodSpending = periodSpendingTotal(for: period, date: anchor)
        balanceCategoryBreakdown = categoryBreakdownByPeriod(period: period, date: anchor)
    }

    var hasActiveBitcoinDigitalWallet: Bool {
        let request = NSFetchRequest<Account>(entityName: "Account")
        request.predicate = NSPredicate(format: "currency == %@ AND isHidden == NO", "BTC")
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    func setCategorySortDescending(_ descending: Bool) {
        categorySortDescending = descending
        UserDefaults.standard.set(descending, forKey: Self.categorySortDescendingKey)
    }

    var showsUsdBtcEasterEgg: Bool {
        hasActiveBitcoinDigitalWallet && !(usdBtcReport?.bills.isEmpty ?? true)
    }

    var usdBtcLookbackTitle: String {
        BillBtcBacktest.LookbackPreset.fromStoredMonths(usdBtcMonthsBack).title
    }

    func setUsdBtcMonthsBack(_ months: Int) {
        let resolved = BillBtcBacktest.LookbackPreset.fromStoredMonths(months).rawValue
        guard resolved != usdBtcMonthsBack else { return }
        usdBtcMonthsBack = resolved
        UserDefaults.standard.set(resolved, forKey: Self.usdBtcMonthsBackKey)
    }

    func toggleUsdBtcBill(_ name: String) {
        if usdBtcExcludedBillNames.contains(name) {
            usdBtcExcludedBillNames.remove(name)
        } else {
            usdBtcExcludedBillNames.insert(name)
        }
        UserDefaults.standard.set(Array(usdBtcExcludedBillNames), forKey: Self.usdBtcExcludedBillsKey)
    }

    func isUsdBtcBillIncluded(_ name: String) -> Bool {
        !usdBtcExcludedBillNames.contains(name)
    }

    func orderedUsdBtcNames(_ names: [String]) -> [String] {
        BillBtcBacktest.orderedNames(names, by: usdBtcBillOrder)
    }

    func setUsdBtcBillOrder(_ names: [String]) {
        let resolved = names.filter { !$0.isEmpty }
        guard resolved != usdBtcBillOrder else { return }
        usdBtcBillOrder = resolved
        UserDefaults.standard.set(resolved, forKey: Self.usdBtcBillOrderKey)
        if var report = usdBtcReport {
            report.bills = BillBtcBacktest.orderedBills(report.bills, by: resolved)
            report.trackedBillNames = orderedUsdBtcNames(report.trackedBillNames)
            usdBtcReport = report
        }
        usdBtcAvailableBillNames = orderedUsdBtcNames(usdBtcAvailableBillNames)
    }
    
    func setCreditCardViewMode(_ mode: CreditCardViewMode) {
        creditCardViewMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.lastCreditCardViewModeKey)
    }
    
    /// Jumps to the current period (today's week/month/year)
    func jumpToCurrentPeriod() {
        applyAnchorDate(presentPeriodAnchor())
    }

    /// Moves the selected week/month/year by `offset` periods. Ignores moves into the future.
    func shiftPeriod(_ offset: Int) {
        guard offset != 0 else { return }
        let target = adjacentAnchorDate(offset: offset)
        if offset > 0, isAnchorAfterPresentPeriod(target) { return }
        applyAnchorDate(target)
    }

    func presentPeriodAnchor() -> Date {
        let now = Date()
        switch lastUsedWalletPeriod {
        case .week:
            return startOfWeek(for: now)
        case .month:
            return calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        case .year:
            return calendar.date(from: DateComponents(year: calendar.component(.year, from: now), month: 1, day: 1)) ?? now
        }
    }

    func isAnchorAfterPresentPeriod(_ date: Date) -> Bool {
        startOfPeriod(for: date) > presentPeriodAnchor()
    }

    private func startOfPeriod(for date: Date) -> Date {
        switch lastUsedWalletPeriod {
        case .week:
            return startOfWeek(for: date)
        case .month:
            return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
        case .year:
            return calendar.date(from: DateComponents(year: calendar.component(.year, from: date), month: 1, day: 1)) ?? date
        }
    }

    private func applyAnchorDate(_ date: Date) {
        switch lastUsedWalletPeriod {
        case .week:
            selectedWeekStart = startOfWeek(for: date)
            loadWeekReport()
        case .month:
            selectedMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
            loadMonthlyReport()
        case .year:
            selectedYear = calendar.component(.year, from: date)
            loadYearWrapReport()
        }
    }
    
    /// Checks if there's data available for a specific period.
    /// Uses one date-only fetch, then answers later periods from memory.
    func hasDataForPeriod(_ period: WalletPeriod, date: Date) -> Bool {
        let (start, end) = periodBounds(for: period, date: date)
        let days = activityDayStartsCache()
        var day = calendar.startOfDay(for: start)
        while day < end {
            if days.contains(day) { return true }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return false
    }

    private func activityDayStartsCache() -> Set<Date> {
        if let activityDayStarts { return activityDayStarts }
        let request = NSFetchRequest<NSDictionary>(entityName: "LedgerEntry")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["date"]
        let rows = (try? context.fetch(request)) ?? []
        var days = Set<Date>()
        days.reserveCapacity(rows.count)
        for row in rows {
            if let date = row["date"] as? Date {
                days.insert(calendar.startOfDay(for: date))
            }
        }
        activityDayStarts = days
        return days
    }

    func currentAnchorDate() -> Date {
        switch lastUsedWalletPeriod {
        case .week:
            return startOfWeek(for: selectedWeekStart)
        case .month:
            return calendar.date(from: calendar.dateComponents([.year, .month], from: selectedMonth)) ?? selectedMonth
        case .year:
            return calendar.date(from: DateComponents(year: selectedYear, month: 1, day: 1)) ?? Date()
        }
    }

    func adjacentAnchorDate(offset: Int) -> Date {
        let current = currentAnchorDate()
        switch lastUsedWalletPeriod {
        case .week:
            return calendar.date(byAdding: .day, value: 7 * offset, to: current) ?? current
        case .month:
            return calendar.date(byAdding: .month, value: offset, to: current) ?? current
        case .year:
            return calendar.date(byAdding: .year, value: offset, to: current) ?? current
        }
    }

    func periodTitle(for period: WalletPeriod, date: Date) -> String {
        switch period {
        case .week:
            let start = startOfWeek(for: date)
            guard let end = calendar.date(byAdding: .day, value: 6, to: start) else { return "Week" }
            let dayMonth = DateFormatter()
            dayMonth.dateFormat = "MMM d"
            let year = DateFormatter()
            year.dateFormat = "yyyy"
            let startY = calendar.component(.year, from: start)
            let endY = calendar.component(.year, from: end)
            let startStr = startY != endY ? "\(dayMonth.string(from: start)), \(year.string(from: start))" : dayMonth.string(from: start)
            let endStr = startY != endY ? "\(dayMonth.string(from: end)), \(year.string(from: end))" : dayMonth.string(from: end)
            return "\(startStr) – \(endStr)"
        case .month:
            let f = DateFormatter()
            f.dateFormat = "MMMM yyyy"
            let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
            return f.string(from: monthStart)
        case .year:
            return String(calendar.component(.year, from: date))
        }
    }

    func makeSnapshot(period: WalletPeriod, date: Date) -> ActivityPeriodSnapshot {
        let (start, end) = periodBounds(for: period, date: date)
        var income: Decimal = 0
        var expenses: Decimal = 0
        var fees: Decimal = 0
        var byCategory: [String: Decimal] = [:]
        var salesTaxPaid = SalesTaxPaidSummary()
        let entries = fetchEntries(from: start, to: end)
        for entry in entries {
            let effect = activityEffect(entry)
            guard effect.include else { continue }
            income += effect.income
            expenses += effect.purchase
            fees += effect.fee
            if effect.categoryAmount != 0 {
                byCategory[effect.category, default: 0] += effect.categoryAmount
            }
            if effect.salesTax > 0 {
                byCategory["Sales Tax", default: 0] += effect.salesTax
                let business = entry.account?.accountScope == "business" || entry.isBusinessExpenseFlag
                if business {
                    salesTaxPaid.business += effect.salesTax
                } else {
                    salesTaxPaid.personal += effect.salesTax
                }
                let taxCategory = entry.taxCategoryValue
                let spendCategory = entry.category ?? ""
                if business && (taxCategory == "COGS / Parts" || spendCategory == "COGS / Parts") {
                    salesTaxPaid.resaleFlags.append(SalesTaxResaleFlag(
                        id: entry.id?.uuidString ?? entry.objectID.uriRepresentation().absoluteString,
                        title: entry.title?.isEmpty == false ? entry.title! : "Purchase",
                        tax: effect.salesTax
                    ))
                }
            }
            if effect.fee > 0 {
                byCategory["Digital Wallet Fees", default: 0] += effect.fee
            }
        }
        salesTaxPaid.resaleFlags.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        byCategory = byCategory.filter { $0.value > 0 }
        let comparison = comparablePreviousSpending(for: period, date: date)
        return ActivityPeriodSnapshot(
            period: period,
            anchorDate: date,
            title: periodTitle(for: period, date: date),
            income: income,
            expenses: expenses,
            digitalWalletFees: fees,
            previousComparableSpending: comparison.previous,
            isCurrentPeriodInProgress: comparison.inProgress,
            creditCardSpending: creditCardSpending(for: period, date: date),
            byCategory: byCategory.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
            salesTaxPaid: salesTaxPaid
        )
    }

    /// Spending total for a period. Repeated calls with the same period, scope, and Bitcoin rate reuse the last result.
    func periodSpendingTotal(for period: WalletPeriod, date: Date? = nil) -> Decimal {
        let anchor = date ?? presentPeriodAnchor()
        let key = activityDisplayKey(period: period, date: anchor)
        if let cached = spendingByKey[key] { return cached }
        let (start, end) = periodBounds(for: period, date: anchor)
        let total = fetchEntries(from: start, to: end).reduce(Decimal(0)) { sum, entry in
            sum + activityEffect(entry).netSpending
        }
        spendingByKey[key] = total
        return total
    }

    func refreshAdjacentSnapshots() {
        let period = lastUsedWalletPeriod
        currentPeriodSnapshot = makeSnapshot(period: period, date: currentAnchorDate())
        previousPeriodSnapshot = makeSnapshot(period: period, date: adjacentAnchorDate(offset: -1))
        let nextDate = adjacentAnchorDate(offset: 1)
        nextPeriodSnapshot = isAnchorAfterPresentPeriod(nextDate)
            ? nil
            : makeSnapshot(period: period, date: nextDate)
    }

    func periodBounds(for period: WalletPeriod, date: Date) -> (Date, Date) {
        switch period {
        case .week:
            let weekStart = startOfWeek(for: date)
            let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart
            return (weekStart, weekEnd)
        case .month:
            let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
            let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
            return (monthStart, monthEnd)
        case .year:
            let year = calendar.component(.year, from: date)
            let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? date
            let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart) ?? yearStart
            return (yearStart, yearEnd)
        }
    }

    /// Previous-period spending (expenses + fees). If `date`'s period contains today, compares through the same elapsed time last period.
    func comparablePreviousSpending(for period: WalletPeriod, date: Date) -> (previous: Decimal?, inProgress: Bool) {
        let (start, end) = periodBounds(for: period, date: date)
        let now = Date()
        let inProgress = now >= start && now < end
        let previousDate = adjacentAnchorDate(offset: -1, from: date, period: period)
        let (prevStart, prevEnd) = periodBounds(for: period, date: previousDate)
        let compareEnd: Date
        if inProgress {
            let elapsed = now.timeIntervalSince(start)
            compareEnd = min(prevStart.addingTimeInterval(elapsed), prevEnd)
        } else {
            compareEnd = prevEnd
        }
        let previous = spendingIncludingFees(from: prevStart, to: compareEnd)
        return (previous, inProgress)
    }

    private func adjacentAnchorDate(offset: Int, from date: Date, period: WalletPeriod) -> Date {
        switch period {
        case .week:
            return calendar.date(byAdding: .day, value: 7 * offset, to: startOfWeek(for: date)) ?? date
        case .month:
            let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
            return calendar.date(byAdding: .month, value: offset, to: monthStart) ?? date
        case .year:
            return calendar.date(byAdding: .year, value: offset, to: date) ?? date
        }
    }

    private func spendingIncludingFees(from start: Date, to end: Date) -> Decimal {
        return fetchEntries(from: start, to: end).reduce(Decimal(0)) { sum, entry in
            sum + activityEffect(entry).netSpending
        }
    }

    func setLastUsedWalletPeriod(_ p: WalletPeriod) {
        lastUsedWalletPeriod = p
        UserDefaults.standard.set(p.rawValue, forKey: Self.lastPeriodKey)
        balanceCacheKey = nil
    }

    func refresh() {
        loadMonthlyReport()
        loadYearWrapReport()
        loadWeekReport()
        Task { await loadUsdBtcReport() }
    }

    func loadMonthlyReport() {
        isLoading = true
        errorMessage = nil
        monthlyReport = nil

        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: selectedMonth))!
        guard let end = calendar.date(byAdding: .month, value: 1, to: start) else {
            isLoading = false
            return
        }

        let oldestTrend = calendar.date(byAdding: .month, value: -5, to: start) ?? start
        let trendOrigin = calendar.date(from: calendar.dateComponents([.year, .month], from: oldestTrend)) ?? start
        let trendEntries = fetchEntries(from: trendOrigin, to: end)
        let entries = filterEntries(trendEntries, from: start, to: end)
        var income: Decimal = 0
        var expenses: Decimal = 0
        var fees: Decimal = 0
        var byCategory: [String: Decimal] = [:]

        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            
            guard includeInActivity(entry) else { continue }
            
            if usd > 0 {
                income += usd
            } else {
                expenses += abs(usd)
                let cat = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
                byCategory[cat, default: 0] += abs(usd)
            }
            if isDigitalWallet(account) {
                let fee = calculateDigitalWalletFee(for: entry, account: account, btcService: bitcoinPriceService)
                fees += fee
                if fee > 0 {
                    byCategory["Digital Wallet Fees", default: 0] += fee
                }
            }
        }

        let trendMonths = (0..<6).reversed().compactMap { offset -> (Date, Decimal, Decimal)? in
            guard let m = calendar.date(byAdding: .month, value: -offset, to: start) else { return nil }
            let mStart = calendar.date(from: calendar.dateComponents([.year, .month], from: m))!
            guard let mEnd = calendar.date(byAdding: .month, value: 1, to: mStart) else { return nil }
            let es = filterEntries(trendEntries, from: mStart, to: mEnd)
            var inc: Decimal = 0, exp: Decimal = 0
            for e in es {
                guard let acct = e.account, !acct.isHiddenFlag else { continue }
                let u = reportUSDAmount(for: e, account: acct, btcService: bitcoinPriceService)
                
                guard includeInActivity(e) else { continue }
                
                if u > 0 { inc += u } else { exp += abs(u) }
            }
            return (mStart, inc, exp)
        }

        let range = calendar.range(of: .day, in: .month, for: start)!
        let dayCount = range.count
        let daysPerWeek = max(1, (dayCount + 4) / 5)
        var weekly: [Decimal] = Array(repeating: Decimal(0), count: 5)
        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            guard usd < 0 else { continue }
            
            guard includeInActivity(entry) else { continue }
            
            let d = calendar.component(.day, from: entry.date ?? start)
            let weekIndex = min(4, (d - 1) / daysPerWeek)
            weekly[weekIndex] += abs(usd)
        }

        monthlyReport = MonthlyReportData(
            income: income,
            expenses: expenses,
            digitalWalletFees: fees,
            byCategory: byCategory.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
            trendMonths: trendMonths,
            weeklyBreakdown: weekly,
            month: start
        )
        isLoading = false
        if lastUsedWalletPeriod == .month {
            refreshAdjacentSnapshots()
        }
    }

    func loadYearWrapReport() {
        isLoading = true
        errorMessage = nil
        yearWrapReport = nil

        let start = calendar.date(from: DateComponents(year: selectedYear, month: 1, day: 1))!
        guard let end = calendar.date(byAdding: .year, value: 1, to: start) else {
            isLoading = false
            return
        }

        let entries = fetchEntries(from: start, to: end)
        var income: Decimal = 0
        var expenses: Decimal = 0
        var fees: Decimal = 0
        var byCategory: [String: Decimal] = [:]
        var monthly: [(Date, Decimal, Decimal, Decimal)] = []

        for monthOffset in 0..<12 {
            guard let m = calendar.date(byAdding: .month, value: monthOffset, to: start) else { continue }
            let mStart = calendar.date(from: calendar.dateComponents([.year, .month], from: m))!
            guard let mEnd = calendar.date(byAdding: .month, value: 1, to: mStart) else { continue }
            let es = filterEntries(entries, from: mStart, to: mEnd)
            var inc: Decimal = 0, exp: Decimal = 0, f: Decimal = 0
            for e in es {
                guard let acct = e.account, !acct.isHiddenFlag else { continue }
                let u = reportUSDAmount(for: e, account: acct, btcService: bitcoinPriceService)
                
                guard includeInActivity(e) else { continue }
                
                if u > 0 { inc += u } else { exp += abs(u) }
                if isDigitalWallet(acct) {
                    f += calculateDigitalWalletFee(for: e, account: acct, btcService: bitcoinPriceService)
                }
            }
            monthly.append((mStart, inc, exp, f))
        }

        // Yearly totals from all entries (with credit card filtering)
        income = 0
        expenses = 0
        fees = 0
        byCategory = [:]
        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            let u = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            
            guard includeInActivity(entry) else { continue }
            
            if u > 0 { income += u } else {
                expenses += abs(u)
                let cat = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
                byCategory[cat, default: 0] += abs(u)
            }
            if isDigitalWallet(account) {
                let fee = calculateDigitalWalletFee(for: entry, account: account, btcService: bitcoinPriceService)
                fees += fee
                // Add fees to category breakdown
                if fee > 0 {
                    byCategory["Digital Wallet Fees", default: 0] += fee
                }
            }
        }

        let rate: Decimal? = income > 0 ? (income - expenses) / income : nil
        yearWrapReport = YearWrapData(
            year: selectedYear,
            income: income,
            expenses: expenses,
            digitalWalletFees: fees,
            savingsRate: rate,
            byCategory: byCategory.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
            monthlyBreakdown: monthly
        )
        isLoading = false
        if lastUsedWalletPeriod == .year {
            refreshAdjacentSnapshots()
        }
    }

    func loadWeekReport() {
        isLoading = true
        errorMessage = nil
        weeklyReport = nil

        let start = startOfWeek(for: selectedWeekStart)
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else {
            isLoading = false
            return
        }

        let entries = fetchEntries(from: start, to: end)
        var income: Decimal = 0
        var expenses: Decimal = 0
        var fees: Decimal = 0
        var byCategory: [String: Decimal] = [:]
        var daily: [(day: Date, expenses: Decimal)] = []

        for dayOffset in 0..<7 {
            guard let d = calendar.date(byAdding: .day, value: dayOffset, to: start) else { continue }
            let dStart = calendar.startOfDay(for: d)
            guard let dEnd = calendar.date(byAdding: .day, value: 1, to: dStart) else { continue }
            let es = filterEntries(entries, from: dStart, to: dEnd)
            var exp: Decimal = 0
            for e in es {
                guard let acct = e.account, !acct.isHiddenFlag else { continue }
                let u = reportUSDAmount(for: e, account: acct, btcService: bitcoinPriceService)
                
                guard includeInActivity(e) else { continue }
                
                if u > 0 { income += u } else {
                    let a = abs(u)
                    expenses += a
                    exp += a
                    let cat = e.category?.isEmpty == false ? e.category! : "Uncategorized"
                    byCategory[cat, default: 0] += a
                }
                if isDigitalWallet(acct) {
                    let fee = calculateDigitalWalletFee(for: e, account: acct, btcService: bitcoinPriceService)
                    fees += fee
                    // Add fees to category breakdown
                    if fee > 0 {
                        byCategory["Digital Wallet Fees", default: 0] += fee
                    }
                }
            }
            daily.append((day: dStart, expenses: exp))
        }

        weeklyReport = WeeklyReportData(
            weekStart: start,
            income: income,
            expenses: expenses,
            digitalWalletFees: fees,
            byCategory: byCategory.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
            dailyBreakdown: daily
        )
        isLoading = false
        if lastUsedWalletPeriod == .week {
            refreshAdjacentSnapshots()
        }
    }

    func startOfWeek(for date: Date) -> Date {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: date) else { return date }
        return interval.start
    }
    
    /// Previous-period spending including fees. Uses month-to-date (or equivalent) when the selected period is still in progress.
    func previousPeriodExpenses(for period: WalletPeriod) -> Decimal? {
        comparablePreviousSpending(for: period, date: currentAnchorDate()).previous
    }

    func isCurrentPeriodInProgress(_ period: WalletPeriod) -> Bool {
        comparablePreviousSpending(for: period, date: currentAnchorDate()).inProgress
    }

    func loadUsdBtcReport() async {
        guard hasActiveBitcoinDigitalWallet else {
            usdBtcReport = nil
            usdBtcAvailableBillNames = []
            usdBtcEasterEggEligible = false
            usdBtcIsLoading = false
            return
        }
        usdBtcIsLoading = true
        errorMessage = nil
        defer { usdBtcIsLoading = false }
        let now = Date()
        let lookbackMonths = BillBtcBacktest.maxSliderLookbackMonths
        let start = calendar.date(byAdding: .month, value: -lookbackMonths, to: now)!
        let startOfStart = calendar.date(from: calendar.dateComponents([.year, .month], from: start))!
        await bitcoinPriceService.ensureHistoricalPrices(from: startOfStart, to: now)
        let currentPrice = bitcoinPriceService.btcToUsdRate

        let rangeEnd = calendar.date(byAdding: .month, value: lookbackMonths, to: startOfStart) ?? now
        let allEntries = fetchEntries(from: startOfStart, to: rangeEnd)
        let candidates: [BillBtcBacktest.LedgerCandidate] = allEntries.compactMap { entry in
            guard let account = entry.account, !account.isHiddenFlag, let date = entry.date else { return nil }
            guard BillBtcBacktest.isUsdBtcBillPayment(kind: entry.storedKind, isCredit: entry.isCredit) else { return nil }
            let usd = abs(reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService))
            let btcQty = bitcoinSpendAmount(for: entry)
            let btc: Decimal? = btcQty > 0 ? btcQty : nil
            let price = entry.btcPriceAtTransactionDecimal > 0 ? entry.btcPriceAtTransactionDecimal : nil
            let display = BillBtcBacktest.paymentDisplayTitle(
                title: entry.title ?? "",
                billName: entry.bill?.name,
                notes: entry.notes
            )
            return BillBtcBacktest.LedgerCandidate(
                date: date,
                title: display,
                usd: usd,
                btc: btc,
                price: price,
                billName: entry.bill?.name ?? display,
                billSeriesId: entry.bill?.seriesId,
                category: entry.category,
                source: entry.sourceValue,
                kind: entry.storedKind
            )
        }

        let templates = BillBtcBacktest.bitcoinPaidTemplates(
            from: trackedBillTemplates(),
            candidates: candidates
        )
        guard !templates.isEmpty else {
            usdBtcAvailableBillNames = []
            usdBtcEasterEggEligible = false
            usdBtcReport = nil
            return
        }

        let btcCandidates = candidates.filter { ($0.btc ?? 0) > 0 }
        var billMonthPoints = Array(repeating: [UsdBtcMonthPoint](), count: templates.count)
        var billUsd = Array(repeating: Decimal(0), count: templates.count)
        var billBtcAt = Array(repeating: Decimal(0), count: templates.count)
        var billBtcNow = Array(repeating: Decimal(0), count: templates.count)

        for offset in 0..<lookbackMonths {
            guard let m = calendar.date(byAdding: .month, value: offset, to: startOfStart) else { continue }
            let mStart = calendar.date(from: calendar.dateComponents([.year, .month], from: m))!
            guard let mEnd = calendar.date(byAdding: .month, value: 1, to: mStart) else { continue }
            if mStart > now { continue }

            var used = Set<Int>()

            for (templateIndex, template) in templates.enumerated() {
                let due = BillBtcBacktest.dueDate(inMonth: mStart, day: template.dueDay, calendar: calendar)
                let matchIdx = BillBtcBacktest.matchingIndex(
                    template: template,
                    in: btcCandidates,
                    used: used,
                    monthStart: mStart,
                    monthEnd: mEnd,
                    calendar: calendar
                )
                let actual: BillBtcBacktest.LedgerCandidate?
                if let matchIdx {
                    used.insert(matchIdx)
                    actual = btcCandidates[matchIdx]
                } else {
                    actual = nil
                }
                let historical = bitcoinPriceService.historicalUSDPrice(on: actual?.date ?? due)
                guard BillBtcBacktest.shouldIncludeUsdBtcMonth(
                    monthStart: mStart,
                    now: now,
                    hasActualPayment: actual != nil,
                    historicalPrice: historical,
                    calendar: calendar
                ) else { continue }
                guard let amount = BillBtcBacktest.monthAmount(
                    template: template,
                    dueDate: due,
                    actual: actual,
                    historicalPrice: historical,
                    currentPrice: currentPrice,
                    now: now,
                    calendar: calendar,
                    lookbackStart: startOfStart
                ) else { continue }

                let nowValue = amount.btc * (currentPrice > 0 ? currentPrice : amount.price)
                let point = UsdBtcMonthPoint(
                    month: mStart,
                    usdExpenses: amount.usd,
                    btcAtTime: amount.btc,
                    btcValueNow: nowValue,
                    btcAmount: amount.btc,
                    avgBtcPrice: amount.price,
                    isEstimate: amount.isEstimate
                )
                billMonthPoints[templateIndex].append(point)
                billUsd[templateIndex] += amount.usd
                billBtcAt[templateIndex] += amount.btc
                billBtcNow[templateIndex] += nowValue
            }
        }

        let bills: [UsdBtcBillSeries] = templates.enumerated().compactMap { index, template in
            let points = billMonthPoints[index]
            guard points.contains(where: { !$0.isEstimate }) else { return nil }
            return UsdBtcBillSeries(
                name: template.name,
                months: points,
                totalUsd: billUsd[index],
                totalBtcAtTime: billBtcAt[index],
                totalBtcValueNow: billBtcNow[index]
            )
        }

        usdBtcAvailableBillNames = orderedUsdBtcNames(bills.map(\.name))
        let orderedBills = BillBtcBacktest.orderedBills(bills, by: usdBtcAvailableBillNames)

        let includedMonths: [UsdBtcMonthPoint]
        let includedActual: Int
        let includedEstimated: Int
        let includedUsd: Decimal
        let includedBtcAt: Decimal
        let includedBtcNow: Decimal
        if bills.isEmpty {
            includedMonths = []
            includedActual = 0
            includedEstimated = 0
            includedUsd = 0
            includedBtcAt = 0
            includedBtcNow = 0
        } else {
            var combined: [Date: UsdBtcMonthPoint] = [:]
            for bill in bills {
                for point in bill.months {
                    if var existing = combined[point.month] {
                        existing.usdExpenses += point.usdExpenses
                        existing.btcAtTime += point.btcAtTime
                        existing.btcValueNow += point.btcValueNow
                        existing.btcAmount += point.btcAmount
                        existing.isEstimate = existing.isEstimate && point.isEstimate
                        combined[point.month] = existing
                    } else {
                        combined[point.month] = point
                    }
                }
            }
            includedMonths = combined.keys.sorted().compactMap { combined[$0] }
            includedActual = includedMonths.filter { !$0.isEstimate }.count
            includedEstimated = includedMonths.filter(\.isEstimate).count
            includedUsd = bills.reduce(0) { $0 + $1.totalUsd }
            includedBtcAt = bills.reduce(0) { $0 + $1.totalBtcAtTime }
            includedBtcNow = bills.reduce(0) { $0 + $1.totalBtcValueNow }
        }

        let full = UsdBtcReportData(
            months: includedMonths,
            bills: orderedBills,
            totalUsd: includedUsd,
            totalBtcAtTime: includedBtcAt,
            totalBtcValueNow: includedBtcNow,
            monthsBack: lookbackMonths,
            trackedBillNames: usdBtcAvailableBillNames,
            estimatedMonths: includedEstimated,
            actualMonths: includedActual
        )
        usdBtcEasterEggEligible = !full.bills.isEmpty
        usdBtcReport = full.bills.isEmpty ? nil : full
    }

    func filteredUsdBtcReport(_ full: UsdBtcReportData) -> UsdBtcReportData {
        let includedBills = BillBtcBacktest.orderedBills(
            full.bills.filter { isUsdBtcBillIncluded($0.name) },
            by: usdBtcBillOrder
        )
        guard includedBills.count != full.bills.count else { return full }
        if includedBills.isEmpty {
            return UsdBtcReportData(
                months: [],
                bills: [],
                totalUsd: 0,
                totalBtcAtTime: 0,
                totalBtcValueNow: 0,
                monthsBack: full.monthsBack,
                trackedBillNames: [],
                estimatedMonths: 0,
                actualMonths: 0
            )
        }

        var combined: [Date: UsdBtcMonthPoint] = [:]
        for bill in includedBills {
            for point in bill.months {
                if var existing = combined[point.month] {
                    existing.usdExpenses += point.usdExpenses
                    existing.btcAtTime += point.btcAtTime
                    existing.btcValueNow += point.btcValueNow
                    existing.btcAmount += point.btcAmount
                    existing.isEstimate = existing.isEstimate && point.isEstimate
                    combined[point.month] = existing
                } else {
                    combined[point.month] = point
                }
            }
        }
        let months = combined.keys.sorted().compactMap { combined[$0] }
        return UsdBtcReportData(
            months: months,
            bills: includedBills,
            totalUsd: includedBills.reduce(0) { $0 + $1.totalUsd },
            totalBtcAtTime: includedBills.reduce(0) { $0 + $1.totalBtcAtTime },
            totalBtcValueNow: includedBills.reduce(0) { $0 + $1.totalBtcValueNow },
            monthsBack: full.monthsBack,
            trackedBillNames: includedBills.map(\.name),
            estimatedMonths: months.filter(\.isEstimate).count,
            actualMonths: months.filter { !$0.isEstimate && $0.usdExpenses > 0 }.count
        )
    }

    func loadExpenseReport() {
        isLoading = true
        errorMessage = nil
        expenseReport = nil

        let start = calendar.startOfDay(for: expenseReportStart)
        var endDay = calendar.startOfDay(for: expenseReportEnd)
        if endDay < start { endDay = start }
        let end = calendar.date(byAdding: .day, value: 1, to: endDay)!

        let entries = fetchEntries(from: start, to: end)
        var rows: [ExpenseReportRow] = []
        var byCategory: [String: Decimal] = [:]
        var total: Decimal = 0

        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            if let aid = expenseReportAccountId, account.id != aid { continue }
            let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            if usd >= 0 { continue }
            guard includeInActivity(entry) else { continue }
            let amount = abs(usd)
            let cat = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
            byCategory[cat, default: 0] += amount
            total += amount
            rows.append(ExpenseReportRow(
                id: entry.id ?? UUID(),
                date: entry.date ?? start,
                title: entry.title ?? "",
                amount: amount,
                category: cat,
                accountName: account.name ?? ""
            ))
        }

        expenseReport = ExpenseReportData(
            start: start,
            end: end,
            accountId: expenseReportAccountId,
            rows: rows.sorted { ($0.date, $0.title) < ($1.date, $1.title) },
            byCategory: byCategory.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
            total: total
        )
        isLoading = false
    }

    func accountsForExpenseReport() -> [Account] {
        fetchNonHiddenAccounts()
    }

    private func fetchEntries(from start: Date, to end: Date) -> [LedgerEntry] {
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        request.predicate = NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, end as NSDate)
        request.sortDescriptors = [NSSortDescriptor(keyPath: \LedgerEntry.date, ascending: true)]
        request.fetchBatchSize = 50
        do {
            return try context.fetch(request)
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    private func filterEntries(_ entries: [LedgerEntry], from start: Date, to end: Date) -> [LedgerEntry] {
        entries.filter { entry in
            guard let date = entry.date else { return false }
            return date >= start && date < end
        }
    }

    private func fetchNonHiddenAccounts() -> [Account] {
        let request = NSFetchRequest<Account>(entityName: "Account")
        request.predicate = NSPredicate(format: "isHidden == NO")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Account.order, ascending: true)]
        request.fetchBatchSize = 50
        do {
            return try context.fetch(request)
        } catch {
            return []
        }
    }

    private var cardNames: [String] {
        creditCardManager?.cards ?? []
    }

    private func includeInActivity(_ entry: LedgerEntry) -> Bool {
        activityEffect(entry).include
    }

    private struct ActivityEffect {
        var include = false
        var income: Decimal = 0
        var purchase: Decimal = 0
        var fee: Decimal = 0
        var salesTax: Decimal = 0
        var category = "Uncategorized"
        var categoryAmount: Decimal = 0
        var netSpending: Decimal { purchase + fee }
    }

    private func activityEffect(_ entry: LedgerEntry) -> ActivityEffect {
        guard let account = entry.account, !account.isHiddenFlag else { return .init() }
        guard ledgerScope.matches(account.accountScope) else { return .init() }
        let usd = abs(reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService))
        let category = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
        switch entry.storedKind {
        case LedgerKind.income:
            return .init(include: true, income: usd)
        case LedgerKind.refund:
            return .init(include: true, purchase: -usd, category: category, categoryAmount: -usd)
        case LedgerKind.fee:
            return .init(include: true, fee: usd, category: "Digital Wallet Fees")
        case LedgerKind.spend:
            let parts = spendingParts(for: entry, account: account, btcService: bitcoinPriceService)
            return .init(
                include: true,
                purchase: parts.principal + parts.salesTax,
                fee: parts.fee,
                salesTax: parts.salesTax,
                category: category,
                categoryAmount: parts.principal
            )
        default:
            return .init()
        }
    }

    private func trackedBillTemplates() -> [BillBtcBacktest.Template] {
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.fetchBatchSize = 50
        let bills = (try? context.fetch(request)) ?? []
        let sources: [BillBtcBacktest.BillSource] = bills.map { bill in
            BillBtcBacktest.BillSource(
                groupingKey: BillBtcBacktest.groupingKey(
                    seriesId: bill.seriesId,
                    billId: bill.id,
                    objectURI: bill.objectID.uriRepresentation().absoluteString
                ),
                name: bill.name ?? "",
                amount: bill.amountDecimal,
                dueDate: bill.dueDate,
                seriesId: bill.seriesId,
                category: bill.category,
                trackInBitcoin: bill.trackInBitcoinFlag
            )
        }
        return BillBtcBacktest.templates(from: sources, calendar: calendar)
    }

    private func bitcoinSpendAmount(for entry: LedgerEntry) -> Decimal {
        if entry.btcAmountDecimal > 0 { return entry.btcAmountDecimal.magnitude }
        guard let account = entry.account, account.currencyCode == "BTC" else { return 0 }
        return entry.amountInCurrency(for: account).magnitude
    }

    /// Fetches income entries (positive USD amounts) within the current period
    func fetchIncomeEntries(period: WalletPeriod) -> [LedgerEntry] {
        let (start, end): (Date, Date) = {
            switch period {
            case .week:
                let weekStart = startOfWeek(for: selectedWeekStart)
                guard let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) else {
                    return (weekStart, weekStart)
                }
                return (weekStart, weekEnd)
            case .month:
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: selectedMonth))!
                guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
                    return (monthStart, monthStart)
                }
                return (monthStart, monthEnd)
            case .year:
                let yearStart = calendar.date(from: DateComponents(year: selectedYear, month: 1, day: 1))!
                guard let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart) else {
                    return (yearStart, yearStart)
                }
                return (yearStart, yearEnd)
            }
        }()
        
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        request.predicate = NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, end as NSDate)
        request.sortDescriptors = [
            NSSortDescriptor(keyPath: \LedgerEntry.date, ascending: false),
            NSSortDescriptor(keyPath: \LedgerEntry.createdAt, ascending: false)
        ]
        
        do {
            let entries = try context.fetch(request)
            // Filter for income entries (positive USD amounts) from non-hidden accounts
            return entries.filter { entry in
                guard let account = entry.account, !account.isHiddenFlag else { return false }
                return entry.storedKind == LedgerKind.income && activityEffect(entry).include
            }
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }
    
    /// Fetches digital wallet fee entries within the current period
    func fetchFeeEntries(period: WalletPeriod) -> [LedgerEntry] {
        let (start, end): (Date, Date) = {
            switch period {
            case .week:
                let weekStart = startOfWeek(for: selectedWeekStart)
                guard let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) else {
                    return (weekStart, weekStart)
                }
                return (weekStart, weekEnd)
            case .month:
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: selectedMonth))!
                guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
                    return (monthStart, monthStart)
                }
                return (monthStart, monthEnd)
            case .year:
                let yearStart = calendar.date(from: DateComponents(year: selectedYear, month: 1, day: 1))!
                guard let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart) else {
                    return (yearStart, yearStart)
                }
                return (yearStart, yearEnd)
            }
        }()
        
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        request.predicate = NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, end as NSDate)
        request.sortDescriptors = [
            NSSortDescriptor(keyPath: \LedgerEntry.date, ascending: false),
            NSSortDescriptor(keyPath: \LedgerEntry.createdAt, ascending: false)
        ]
        
        do {
            let entries = try context.fetch(request)
            // Filter for entries from digital wallet accounts with fees
            return entries.filter { entry in
                guard let account = entry.account, !account.isHiddenFlag else { return false }
                guard isDigitalWallet(account) else { return false }
                guard account.feePercentageDecimal > 0 else { return false }
                let fee = calculateDigitalWalletFee(for: entry, account: account, btcService: bitcoinPriceService)
                return fee > 0
            }
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }
    
    /// Calculates category spending for previous period (for trend comparison)
    func previousPeriodCategorySpending(_ categoryName: String, period: WalletPeriod) -> Decimal {
        let (start, end): (Date, Date) = {
            switch period {
            case .week:
                let weekStart = startOfWeek(for: selectedWeekStart)
                guard let prevWeekStart = calendar.date(byAdding: .day, value: -7, to: weekStart),
                      let prevWeekEnd = calendar.date(byAdding: .day, value: 7, to: prevWeekStart) else {
                    return (weekStart, weekStart)
                }
                return (prevWeekStart, prevWeekEnd)
            case .month:
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: selectedMonth))!
                guard let prevMonth = calendar.date(byAdding: .month, value: -1, to: monthStart),
                      let prevMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: prevMonth)),
                      let prevMonthEnd = calendar.date(byAdding: .month, value: 1, to: prevMonthStart) else {
                    return (monthStart, monthStart)
                }
                return (prevMonthStart, prevMonthEnd)
            case .year:
                let yearStart = calendar.date(from: DateComponents(year: selectedYear, month: 1, day: 1))!
                guard let prevYearStart = calendar.date(from: DateComponents(year: selectedYear - 1, month: 1, day: 1)),
                      let prevYearEnd = calendar.date(byAdding: .year, value: 1, to: prevYearStart) else {
                    return (yearStart, yearStart)
                }
                return (prevYearStart, prevYearEnd)
            }
        }()
        
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        let categoryPredicate: NSPredicate
        if categoryName == "Uncategorized" {
            categoryPredicate = NSPredicate(format: "(category == nil OR category == %@)", "")
        } else {
            categoryPredicate = NSPredicate(format: "category == %@", categoryName)
        }
        
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, end as NSDate),
            categoryPredicate
        ])
        
        do {
            let entries = try context.fetch(request)
            var total: Decimal = 0
            for entry in entries {
                guard let account = entry.account, !account.isHiddenFlag else { continue }
                let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
                if usd < 0 {
                    total += abs(usd)
                }
            }
            return total
        } catch {
            return 0
        }
    }
    
    /// Fetches ledger entries for a specific category within the current period
    func fetchEntriesByCategory(_ categoryName: String, period: WalletPeriod) -> [LedgerEntry] {
        let (start, end): (Date, Date) = {
            switch period {
            case .week:
                let weekStart = startOfWeek(for: selectedWeekStart)
                guard let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) else {
                    return (weekStart, weekStart)
                }
                return (weekStart, weekEnd)
            case .month:
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: selectedMonth))!
                guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
                    return (monthStart, monthStart)
                }
                return (monthStart, monthEnd)
            case .year:
                let yearStart = calendar.date(from: DateComponents(year: selectedYear, month: 1, day: 1))!
                guard let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart) else {
                    return (yearStart, yearStart)
                }
                return (yearStart, yearEnd)
            }
        }()
        
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        let categoryPredicate: NSPredicate
        if categoryName == "Uncategorized" {
            categoryPredicate = NSPredicate(format: "(category == nil OR category == %@)", "")
        } else {
            categoryPredicate = NSPredicate(format: "category == %@", categoryName)
        }
        
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, end as NSDate),
            categoryPredicate
        ])
        request.sortDescriptors = [
            NSSortDescriptor(keyPath: \LedgerEntry.date, ascending: false),
            NSSortDescriptor(keyPath: \LedgerEntry.createdAt, ascending: false)
        ]
        
        do {
            let entries = try context.fetch(request)
            // Filter out entries from hidden accounts
            return entries.filter { entry in
                guard let account = entry.account else { return false }
                return !account.isHiddenFlag
            }
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }
    
    /// Gets category breakdown by period for stacked bar chart.
    /// - Parameter date: Anchor date for the week/month/year. Defaults to the currently selected period.
    func categoryBreakdownByPeriod(period: WalletPeriod, date: Date? = nil) -> ActivityCategoryBreakdown {
        let anchor = date ?? currentAnchorDate()
        let cacheKey = activityDisplayKey(period: period, date: anchor)
        if let cached = breakdownByKey[cacheKey] { return cached }
        let breakdown = makeCategoryBreakdown(period: period, anchor: anchor)
        breakdownByKey[cacheKey] = breakdown
        return breakdown
    }

    private func makeCategoryBreakdown(period: WalletPeriod, anchor: Date) -> ActivityCategoryBreakdown {
        let calendar = Calendar.current
        var result: ActivityCategoryBreakdown = []
        
        let (start, end, periodCount, periodFormatter): (Date, Date, Int, (Date) -> String) = {
            switch period {
            case .week:
                let weekStart = startOfWeek(for: anchor)
                guard let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) else {
                    return (weekStart, weekStart, 0, { _ in "" })
                }
                let dayFormatter = DateFormatter()
                dayFormatter.dateFormat = "EEE"
                let formatter: (Date) -> String = { date in
                    dayFormatter.string(from: date).prefix(3).uppercased()
                }
                return (weekStart, weekEnd, 7, formatter)
            case .month:
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor))!
                guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
                    return (monthStart, monthStart, 0, { _ in "" })
                }
                let formatter: (Date) -> String = { _ in "" }
                return (monthStart, monthEnd, 5, formatter)
            case .year:
                let year = calendar.component(.year, from: anchor)
                let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
                guard let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart) else {
                    return (yearStart, yearStart, 0, { _ in "" })
                }
                let monthFormatter = DateFormatter()
                monthFormatter.dateFormat = "MMM"
                let formatter: (Date) -> String = { date in
                    monthFormatter.string(from: date).prefix(3).uppercased()
                }
                return (yearStart, yearEnd, 12, formatter)
            }
        }()
        
        // Get all categories from the period (filtered by view mode)
        let entries = fetchEntries(from: start, to: end)
        var allCategories: Set<String> = []
        var hasFees = false
        var hasSalesTax = false
        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            guard usd < 0 else { continue }
            
            guard includeInActivity(entry) else { continue }
            
            let parts = spendingParts(for: entry, account: account, btcService: bitcoinPriceService)
            let cat = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
            allCategories.insert(cat)
            if parts.fee > 0 { hasFees = true }
            if parts.salesTax > 0 { hasSalesTax = true }
        }
        if hasFees {
            allCategories.insert("Digital Wallet Fees")
        }
        if hasSalesTax {
            allCategories.insert("Sales Tax")
        }
        // Sort categories, but put fee/tax buckets at the end for better visual hierarchy
        let sortedCategories = Array(allCategories).sorted { cat1, cat2 in
            let trailing = ["Digital Wallet Fees", "Sales Tax"]
            let t1 = trailing.firstIndex(of: cat1) ?? -1
            let t2 = trailing.firstIndex(of: cat2) ?? -1
            if t1 >= 0 || t2 >= 0 {
                if t1 >= 0 && t2 >= 0 { return t1 < t2 }
                return t1 < 0
            }
            return cat1 < cat2
        }
        
        // Get category data for each period
        for periodIndex in 0..<periodCount {
            let periodStart: Date?
            let periodEnd: Date?
            var periodLabel: String?
            
            switch period {
            case .week:
                guard let day = calendar.date(byAdding: .day, value: periodIndex, to: start) else {
                    continue
                }
                let dayStart = calendar.startOfDay(for: day)
                guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
                    continue
                }
                periodStart = dayStart
                periodEnd = dayEnd
            case .month:
                let dayCount = calendar.range(of: .day, in: .month, for: start)?.count ?? 30
                let daysPerWeek = max(1, (dayCount + 4) / 5) // Divide month into 5 roughly equal weeks
                let startDay = periodIndex * daysPerWeek + 1
                let endDay = min((periodIndex + 1) * daysPerWeek, dayCount)
                guard let periodStartDate = calendar.date(byAdding: .day, value: startDay - 1, to: start) else {
                    continue
                }
                // Calculate end date correctly
                let daysInPeriod = endDay - startDay + 1
                guard let periodEndDate = calendar.date(byAdding: .day, value: daysInPeriod, to: periodStartDate) else {
                    continue
                }
                periodStart = periodStartDate
                periodEnd = periodEndDate
                
                // Generate period label directly from day range
                periodLabel = "\(startDay)-\(endDay)"
            case .year:
                guard let monthDate = calendar.date(byAdding: .month, value: periodIndex, to: start) else {
                    continue
                }
                let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: monthDate))!
                guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
                    continue
                }
                periodStart = monthStart
                periodEnd = monthEnd
            }
            
            guard let periodStart = periodStart, let periodEnd = periodEnd else {
                continue
            }
            
            var categoryAmounts: [String: Decimal] = [:]
            let periodEntries = filterEntries(entries, from: periodStart, to: periodEnd)
            
            for entry in periodEntries {
                guard let account = entry.account, !account.isHiddenFlag else { continue }
                let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
                guard usd < 0 else { continue }
                
                guard includeInActivity(entry) else { continue }
                
                let parts = spendingParts(for: entry, account: account, btcService: bitcoinPriceService)
                let cat = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
                categoryAmounts[cat, default: 0] += parts.principal
                if parts.salesTax > 0 {
                    categoryAmounts["Sales Tax", default: 0] += parts.salesTax
                }
                if parts.fee > 0 {
                    categoryAmounts["Digital Wallet Fees", default: 0] += parts.fee
                }
            }
            
            // Create sorted category list for this period (only categories with spending)
            let categories = sortedCategories.compactMap { category -> (name: String, amount: Decimal)? in
                let amount = categoryAmounts[category] ?? 0
                guard amount > 0 else { return nil }
                return (name: category, amount: amount)
            }.sorted { $0.amount > $1.amount }
            
            // Always add period, even if no categories (for proper date display)
            // Generate period label - for month view, use the pre-calculated label, otherwise use formatter
            let finalPeriodLabel: String
            if let preCalculatedLabel = periodLabel {
                finalPeriodLabel = preCalculatedLabel
            } else {
                finalPeriodLabel = periodFormatter(periodStart)
            }
            result.append((period: finalPeriodLabel, categories: categories))
        }
        
        return result
    }
    
    // MARK: - Credit Card Detection
    
    /// Determines if a transaction is a credit card payment (vs. an individual credit card transaction)
    /// Credit card payments are the payments you make TO the credit card, not the individual transactions ON the card
    private func isCreditCardPaymentTransaction(_ entry: LedgerEntry) -> Bool {
        if let account = entry.account, ActivityLedgerRules.isCreditAccount(account.type), entry.isCredit {
            return true
        }
        return ActivityLedgerRules.isCardPaymentTitle(entry.title ?? "", cardNames: cardNames, isCreditEntry: entry.isCredit)
    }
    
    // MARK: - Credit Card Spending Calculation
    
    /// Calculates total credit card spending or payments based on current view mode
    func creditCardSpending(for period: WalletPeriod, date: Date? = nil) -> Decimal {
        let (start, end) = periodBounds(for: period, date: date ?? currentAnchorDate())
        
        let entries = fetchEntries(from: start, to: end)
        var total: Decimal = 0
        
        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            
            switch creditCardViewMode {
            case .payments:
                let isBankSidePayment = !ActivityLedgerRules.isCreditAccount(account.type)
                    && isCreditCardPaymentTransaction(entry)
                    && usd < 0
                if isBankSidePayment {
                    total += abs(usd)
                }
            case .transactions:
                if isCreditCardTransaction(entry) && usd < 0 {
                    total += abs(usd)
                }
            }
        }
        
        return total
    }
    
    /// Determines if a transaction is a credit card transaction (individual spending on a card)
    /// This includes both imported transactions and transactions from bills
    private func isCreditCardTransaction(_ entry: LedgerEntry) -> Bool {
        if isCreditCardPaymentTransaction(entry) { return false }
        if let account = entry.account, ActivityLedgerRules.isCreditAccount(account.type), !entry.isCredit {
            return true
        }
        return ActivityLedgerRules.isCardSpendingTitle(entry.title ?? "", cardNames: cardNames, isCreditEntry: entry.isCredit)
    }
    
    struct CategoryPayeeGroup: Identifiable {
        let id: String
        let title: String
        let amount: Decimal
        let entries: [LedgerEntry]
        var isSingleton: Bool { entries.count == 1 }
    }

    /// Payee/bill groups inside a category. Singletons skip a third disclosure.
    func payeeGroupsForCategory(_ category: String, period: WalletPeriod, date: Date? = nil) -> [CategoryPayeeGroup] {
        let entries = transactionsForCategory(category, period: period, date: date)
        let grouped = CategoryPayeeGrouping.groups(
            entries,
            title: { $0.title },
            amount: { entry in
                guard let account = entry.account else { return .zero }
                if category == "Digital Wallet Fees" {
                    return calculateDigitalWalletFee(for: entry, account: account, btcService: bitcoinPriceService)
                }
                return abs(reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService))
            },
            date: { $0.date ?? .distantPast },
            amountDescending: categorySortDescending
        )
        return grouped.map { group in
            CategoryPayeeGroup(
                id: CategoryPayeeGrouping.key(for: group.title),
                title: group.title,
                amount: group.amount,
                entries: group.items
            )
        }
    }

    /// Gets all transactions for a specific category within a period
    func transactionsForCategory(_ category: String, period: WalletPeriod, date: Date? = nil) -> [LedgerEntry] {
        let (start, end) = periodBounds(for: period, date: date ?? currentAnchorDate())
        
        let entries = fetchEntries(from: start, to: end)
        let categoryName = category.isEmpty ? nil : category
        
        // Special handling for Digital Wallet Fees - return all transactions from digital wallet accounts
        if category == "Digital Wallet Fees" {
            return entries.filter { entry in
                guard let account = entry.account, !account.isHiddenFlag else { return false }
                guard isDigitalWallet(account) else { return false }
                guard account.feePercentageDecimal > 0 else { return false }
                
                let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
                // Include both positive and negative transactions (fees apply to all)
                guard usd != 0 else { return false }
                return includeInActivity(entry) && calculateDigitalWalletFee(for: entry, account: account, btcService: bitcoinPriceService) > 0
            }.sorted { ($0.date ?? Date.distantPast) > ($1.date ?? Date.distantPast) }
        }
        
        // Regular category filtering
        return entries.filter { entry in
            guard let account = entry.account, !account.isHiddenFlag else { return false }
            let usd = reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)
            guard usd < 0 else { return false }
            guard includeInActivity(entry) else { return false }
            
            let entryCategory = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
            return entryCategory == (categoryName ?? "Uncategorized")
        }.sorted { ($0.date ?? Date.distantPast) > ($1.date ?? Date.distantPast) }
    }

    func setLedgerScope(_ scope: LedgerScope) {
        guard ledgerScope != scope else { return }
        let shouldReloadVisiblePeriod = activityIsVisible && hasLoadedActivityReport
        ledgerScope = scope
        invalidateDisplayedActivityCache()
        guard shouldReloadVisiblePeriod else { return }
        loadVisibleActivityPeriod()
    }

    func setTaxYear(_ year: Int) {
        taxYear = year
        loadTaxExpenseReport()
    }

    func creditCardMonthReports(for date: Date) -> [CardMonthReport] {
        let (start, end) = periodBounds(for: .month, date: date)
        let accounts = fetchNonHiddenAccounts().filter {
            ActivityLedgerRules.isCreditAccount($0.type) && ledgerScope.matches($0.accountScope)
        }
        let entries = fetchEntries(from: start, to: end)
        let month = DateFormatter()
        month.dateFormat = "MMM"
        return accounts.map { card in
            let cardNames = [card.name ?? ""] + card.aliases
            let purchases = entries.filter { entry in
                entry.account?.objectID == card.objectID && (entry.storedKind == LedgerKind.spend || entry.storedKind == LedgerKind.fee || entry.storedKind == LedgerKind.refund)
            }
            let payments = entries.filter { entry in
                guard entry.storedKind == LedgerKind.cardPayment else { return false }
                guard let account = entry.account, !ActivityLedgerRules.isCreditAccount(account.type) else { return false }
                if let group = entry.transferGroupIdValue,
                   purchases.contains(where: { $0.transferGroupIdValue == group }) ||
                    entries.contains(where: { $0.account?.objectID == card.objectID && $0.transferGroupIdValue == group }) {
                    return true
                }
                let title = (entry.title ?? "").lowercased()
                return cardNames.contains { name in
                    !name.isEmpty && title.contains(name.lowercased())
                }
            }
            let spent = purchases.reduce(Decimal(0)) { sum, entry in
                let usd = abs(reportUSDAmount(for: entry, account: card, btcService: bitcoinPriceService))
                return sum + LedgerKind.spendingContribution(kind: entry.storedKind, amount: usd, fee: 0)
            }
            let paid = payments.reduce(Decimal(0)) { sum, entry in
                guard let account = entry.account else { return sum }
                return sum + abs(reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService))
            }
            var byCategory: [String: Decimal] = [:]
            var byMerchant: [String: Decimal] = [:]
            let lines: [CardMonthLine] = purchases.map { entry in
                let usd = abs(reportUSDAmount(for: entry, account: card, btcService: bitcoinPriceService))
                let signed = LedgerKind.spendingContribution(kind: entry.storedKind, amount: usd, fee: 0)
                let category = entry.category?.isEmpty == false ? entry.category! : "Uncategorized"
                byCategory[category, default: 0] += signed
                let merchant = entry.displayMerchant.isEmpty ? "Untitled" : entry.displayMerchant
                byMerchant[merchant, default: 0] += signed
                return CardMonthLine(id: entry.objectID, entry: entry, amount: signed, title: entry.title ?? merchant)
            }
            let paymentLines = payments.map { entry in
                let usd = abs(reportUSDAmount(for: entry, account: entry.account!, btcService: bitcoinPriceService))
                return CardMonthLine(id: entry.objectID, entry: entry, amount: usd, title: entry.title ?? "Payment")
            }
            return CardMonthReport(
                id: card.objectID,
                title: "\(month.string(from: start)) \(card.name ?? "Card")",
                spent: spent,
                paid: paid,
                netLabel: LedgerKind.cardNetLabel(spent: spent, paid: paid),
                byCategory: byCategory.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
                byMerchant: byMerchant.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 },
                purchases: lines,
                payments: paymentLines
            )
        }
    }

    func loadTaxExpenseReport() {
        let year = taxYear
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
        let end = calendar.date(byAdding: .year, value: 1, to: start) ?? start
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        request.predicate = NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, end as NSDate)
        let entries = (try? context.fetch(request)) ?? []
        var schedule: [String: [TaxExpenseRow]] = [:]
        var untagged: [TaxExpenseRow] = []
        var owner: [String: [TaxExpenseRow]] = [:]
        var incomeRows: [TaxExpenseRow] = []
        var salesTaxQuarters = Array(repeating: Decimal(0), count: 4)
        var salesTaxResaleRows: [TaxSalesTaxResaleRow] = []

        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            let kind = entry.storedKind
            if kind == LedgerKind.income && account.accountScope == "business" {
                let amount = abs(reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService))
                incomeRows.append(TaxExpenseRow(
                    id: entry.id ?? UUID(),
                    objectID: entry.objectID,
                    date: entry.date ?? start,
                    title: entry.title ?? "",
                    merchant: entry.merchantNameValue,
                    amount: amount,
                    deductible: 0,
                    category: "",
                    accountName: account.name ?? "",
                    receiptNote: entry.receiptNoteValue,
                    section: "income"
                ))
            }

            guard LedgerKind.countsAsSpending(kind),
                  account.accountScope == "business" || entry.isBusinessExpenseFlag,
                  let date = entry.date else { continue }
            let salesTax = entry.countedSalesTax
            let signedTax = kind == LedgerKind.refund ? -salesTax : salesTax
            let month = calendar.component(.month, from: date)
            let quarter = (month - 1) / 3
            if salesTaxQuarters.indices.contains(quarter) {
                salesTaxQuarters[quarter] += signedTax
            }
            if entry.taxCategoryValue == "COGS / Parts" && salesTax > 0 {
                let merchant = entry.merchantNameValue
                let title = merchant.isEmpty ? (entry.title ?? "") : merchant
                salesTaxResaleRows.append(TaxSalesTaxResaleRow(
                    objectID: entry.objectID,
                    date: date,
                    title: title.isEmpty ? "Purchase" : title,
                    accountName: account.name ?? "",
                    tax: signedTax
                ))
            }
        }

        for entry in entries {
            guard let account = entry.account, !account.isHiddenFlag else { continue }
            guard entry.storedKind == LedgerKind.spend || entry.storedKind == LedgerKind.fee || entry.storedKind == LedgerKind.refund else { continue }
            let gross = LedgerKind.spendingContribution(kind: entry.storedKind, amount: abs(reportUSDAmount(for: entry, account: account, btcService: bitcoinPriceService)))
            guard gross != 0 else { continue }
            let category = entry.taxCategoryValue
            let tagged = ScheduleC.categories.contains(category)
            let businessAccount = account.accountScope == "business"
            let row = TaxExpenseRow(
                id: entry.id ?? UUID(),
                objectID: entry.objectID,
                date: entry.date ?? start,
                title: entry.title ?? "",
                merchant: entry.merchantNameValue,
                amount: gross,
                deductible: ScheduleC.deductible(category: tagged ? category : nil, gross: gross),
                category: tagged ? category : "",
                accountName: account.name ?? "",
                receiptNote: entry.receiptNoteValue,
                section: businessAccount ? (tagged ? "schedule_c" : "untagged") : "owner_paid"
            )
            if businessAccount && tagged {
                schedule[category, default: []].append(row)
            } else if businessAccount && entry.isBusinessExpenseFlag {
                untagged.append(row)
            } else if !businessAccount && entry.isBusinessExpenseFlag && tagged {
                owner[category, default: []].append(row)
            }
        }

        func sections(_ buckets: [String: [TaxExpenseRow]]) -> [TaxCategorySection] {
            ScheduleC.categories.compactMap { name in
                guard let rows = buckets[name], !rows.isEmpty else { return nil }
                let gross = rows.reduce(Decimal(0)) { $0 + $1.amount }
                return TaxCategorySection(
                    name: name,
                    gross: gross,
                    deductible: ScheduleC.deductible(category: name, gross: gross),
                    rows: rows.sorted { $0.date > $1.date }
                )
            }
        }

        taxReport = TaxExpenseReport(
            year: year,
            scheduleC: sections(schedule),
            untagged: untagged.sorted { $0.date > $1.date },
            ownerPaid: sections(owner),
            grossIncome: incomeRows.reduce(Decimal(0)) { $0 + $1.amount },
            incomeRows: incomeRows.sorted { $0.date > $1.date },
            salesTaxQuarters: salesTaxQuarters,
            salesTaxResaleRows: salesTaxResaleRows.sorted { $0.date > $1.date }
        )
    }

    func taxReportEntry(for objectID: NSManagedObjectID) -> LedgerEntry? {
        guard let entry = try? context.existingObject(with: objectID) as? LedgerEntry,
              !entry.isDeleted else { return nil }
        return entry
    }

    func taxCSV(_ report: TaxExpenseReport) -> String {
        var lines = ["section,date,account,merchant,title,category,amount,deductible,receipt"]
        func append(_ rows: [TaxExpenseRow]) {
            for row in rows {
                lines.append([
                    row.section,
                    isoDay(row.date),
                    csv(row.accountName),
                    csv(row.merchant),
                    csv(row.title),
                    csv(row.category),
                    "\(row.amount)",
                    "\(row.deductible)",
                    csv(row.receiptNote)
                ].joined(separator: ","))
            }
        }
        for section in report.scheduleC { append(section.rows) }
        append(report.untagged)
        for section in report.ownerPaid { append(section.rows) }
        append(report.incomeRows)
        lines.append("")
        lines.append("summary,gross_income,\(report.grossIncome)")
        lines.append("summary,deductible_expenses,\(report.deductibleTotal)")
        lines.append("summary,untagged_business,\(report.untaggedTotal)")
        lines.append("summary,net_profit,\(report.netProfit)")
        for (index, amount) in report.salesTaxQuarters.enumerated() {
            lines.append("summary,sales_tax_q\(index + 1),\(amount)")
        }
        return lines.joined(separator: "\n")
    }

    private func isoDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func csv(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}
