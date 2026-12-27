//
//  ReportsView.swift
//  BillsAndBalance
//
//  Activity: pushed from Balance. Apple Card-style paging between periods.
//  Each page is a ScrollView + 16pt inset + snapshot cards. No wrapping NavigationStack.
//

import SwiftUI

private struct ActivityNamedSheet: Identifiable {
    let id: String
}

struct ReportsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var categoryManager: CategoryManager
    @State private var appeared = false
    @State private var selectedCategory: String?
    @State private var expandedCategories: Set<String> = []
    @State private var selectedTransaction: LedgerEntry?
    @State private var showCategorizeReview = false
    @State private var showingUsdBtcBacktest = false
    @State private var showingTaxReport = false
    @State private var selectedAnchor: Date?
    @State private var isRecenteringPager = false
    @State private var cachedPageAnchors: [Date] = []

    private var walletPeriod: ReportsViewModel.WalletPeriod {
        reportsViewModel.lastUsedWalletPeriod
    }

    private var scopeBinding: Binding<LedgerScope> {
        Binding(
            get: { reportsViewModel.ledgerScope },
            set: { reportsViewModel.setLedgerScope($0) }
        )
    }

    private var walletPeriodBinding: Binding<ReportsViewModel.WalletPeriod> {
        Binding(
            get: { reportsViewModel.lastUsedWalletPeriod },
            set: { reportsViewModel.setLastUsedWalletPeriod($0) }
        )
    }

    var body: some View {
        periodPager
        .background(DashboardBackground())
        .hideTopScrollEdgeEffect()
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("Close")
            }
            ToolbarItem(placement: .principal) {
                segmentedPeriodPicker
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let uncatCount = accountViewModel.uncategorizedEntryCount()
                    if uncatCount > 0 {
                        Button {
                            showCategorizeReview = true
                        } label: {
                            Label("Review Uncategorized (\(uncatCount))", systemImage: "tag")
                        }
                    }
                    Button {
                        showingTaxReport = true
                    } label: {
                        Label("Tax Expense Report", systemImage: "doc.text")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title2)
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(item: Binding(
            get: { selectedCategory.map { ActivityNamedSheet(id: $0) } },
            set: { selectedCategory = $0?.id }
        )) { item in
            CategoryTransactionsView(
                category: item.id,
                period: walletPeriod
            )
            .environmentObject(reportsViewModel)
            .environmentObject(accountViewModel)
            .environmentObject(bitcoinPriceService)
            .environmentObject(categoryManager)
        }
        .sheet(item: Binding(
            get: { selectedTransaction.map { LedgerEntrySheetItem($0) } },
            set: { selectedTransaction = $0?.entry }
        ), onDismiss: {
            reportsViewModel.refresh()
        }) { item in
            TransactionEditorSheet(entry: item.entry)
                .environmentObject(accountViewModel)
                .environmentObject(bitcoinPriceService)
                .environmentObject(categoryManager)
        }
        .sheet(isPresented: $showCategorizeReview, onDismiss: {
            reportsViewModel.refresh()
        }) {
            CategorizeImportsView()
                .environmentObject(accountViewModel)
                .environmentObject(categoryManager)
        }
        .navigationDestination(isPresented: $showingUsdBtcBacktest) {
            UsdBtcBacktestView()
                .environmentObject(reportsViewModel)
                .environmentObject(bitcoinPriceService)
        }
        .task {
            if reportsViewModel.hasActiveBitcoinDigitalWallet {
                await reportsViewModel.loadUsdBtcReport()
            }
        }
        .onAppear {
            reportsViewModel.setActivityVisible(true)
            handleAppear()
        }
        .onDisappear {
            reportsViewModel.setActivityVisible(false)
        }
        .onChange(of: selectedAnchor) { _, newValue in
            if let newValue {
                handleAnchorChange(newValue)
            }
        }
        .onChange(of: reportsViewModel.selectedMonth) { _, _ in
            if walletPeriod == .month, !isRecenteringPager {
                reportsViewModel.loadMonthlyReport()
            }
        }
        .onChange(of: reportsViewModel.lastUsedWalletPeriod) { _, _ in
            handlePeriodChange()
        }
        .onChange(of: reportsViewModel.selectedYear) { _, _ in
            if walletPeriod == .year, !isRecenteringPager {
                reportsViewModel.loadYearWrapReport()
            }
        }
        .onChange(of: reportsViewModel.selectedWeekStart) { _, _ in
            if walletPeriod == .week, !isRecenteringPager {
                reportsViewModel.loadWeekReport()
            }
        }
        .navigationDestination(isPresented: $showingTaxReport) {
            TaxExpenseReportView()
                .environmentObject(reportsViewModel)
        }
    }

    private var periodPager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pageAnchors, id: \.self) { date in
                    activityPage(
                        snapshot: snapshot(for: date),
                        fallbackTitle: reportsViewModel.periodTitle(for: walletPeriod, date: date)
                    )
                    .containerRelativeFrame(.horizontal)
                    .id(date)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $selectedAnchor)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityHint("Swipe left or right to change periods")
    }

    private var pageAnchors: [Date] {
        cachedPageAnchors
    }
    
    private func computePageAnchors() {
        let current = reportsViewModel.currentAnchorDate()
        var dates: [Date] = []
        
        // Add current period first
        dates.append(current)
        
        // Go back in time until we find 3 consecutive periods with no data
        var offset = -1
        var consecutiveEmptyPeriods = 0
        let maxConsecutiveEmpty = 3
        
        while consecutiveEmptyPeriods < maxConsecutiveEmpty && offset > -1000 {
            let date = reportsViewModel.adjacentAnchorDate(offset: offset)
            
            // Stop if we've reached a date more than 10 years in the past
            if let tenYearsAgo = Calendar.current.date(byAdding: .year, value: -10, to: Date()),
               date < tenYearsAgo {
                break
            }
            
            let hasData = reportsViewModel.hasDataForPeriod(walletPeriod, date: date)
            
            if hasData {
                dates.insert(date, at: 0)
                consecutiveEmptyPeriods = 0
            } else {
                consecutiveEmptyPeriods += 1
            }
            
            offset -= 1
        }
        
        // Add next period if it's not in the future and has data
        let next = reportsViewModel.adjacentAnchorDate(offset: 1)
        if !reportsViewModel.isAnchorAfterPresentPeriod(next) {
            if reportsViewModel.hasDataForPeriod(walletPeriod, date: next) {
                dates.append(next)
            }
        }
        
        cachedPageAnchors = dates
    }

    private func snapshot(for date: Date) -> ActivityPeriodSnapshot? {
        let snapshots = [
            reportsViewModel.previousPeriodSnapshot,
            reportsViewModel.currentPeriodSnapshot,
            reportsViewModel.nextPeriodSnapshot
        ].compactMap { $0 }
        return snapshots.first { isSamePeriod($0.anchorDate, date) }
    }

    private func isSamePeriod(_ lhs: Date, _ rhs: Date) -> Bool {
        let calendar = Calendar.current
        switch walletPeriod {
        case .week:
            return calendar.isDate(lhs, equalTo: rhs, toGranularity: .weekOfYear)
        case .month:
            return calendar.isDate(lhs, equalTo: rhs, toGranularity: .month)
        case .year:
            return calendar.isDate(lhs, equalTo: rhs, toGranularity: .year)
        }
    }

    private func activityPage(
        snapshot: ActivityPeriodSnapshot?,
        fallbackTitle: String
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(snapshot?.title ?? fallbackTitle)
                        .font(.title.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LedgerScopeChip(scope: scopeBinding, compact: true)
                }

                if let snapshot {
                    if snapshot.hasActivity {
                        periodCards(from: snapshot)
                    } else {
                        emptyPeriodPlaceholder
                        usdBtcActivityCardIfAvailable
                    }
                } else if reportsViewModel.isLoading {
                    ProgressView("Loading…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                } else {
                    emptyPeriodPlaceholder
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .refreshable {
            reportsViewModel.loadMonthlyReport()
            reportsViewModel.loadYearWrapReport()
            reportsViewModel.loadWeekReport()
        }
    }

    private var emptyPeriodPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.system(size: 44))
                .foregroundStyle(Brand.action)
            Text("No data for this period")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .background(DashboardCardBackground())
    }

    @ViewBuilder
    private func periodCards(from snapshot: ActivityPeriodSnapshot) -> some View {
        WalletTotalSpendingAppleCard(
            expenses: snapshot.totalSpending,
            previousPeriodExpenses: snapshot.previousComparableSpending,
            periodType: snapshot.period,
            appeared: appeared,
            isCurrentPeriodInProgress: snapshot.isCurrentPeriodInProgress,
            anchorDate: snapshot.anchorDate
        )
        usdBtcActivityCardIfAvailable
        WalletIncomeFeesRows(
            income: snapshot.income,
            creditCardSpending: snapshot.period == .month ? 0 : snapshot.creditCardSpending,
            appeared: appeared,
            onIncomeTap: {
                selectedCategory = "Income"
            }
        )
        if snapshot.period == .month, !snapshot.salesTaxPaid.isEmpty {
            SalesTaxPaidCard(
                summary: snapshot.salesTaxPaid,
                scope: reportsViewModel.ledgerScope
            )
        }
        if snapshot.period == .month {
            let cardReports = reportsViewModel.creditCardMonthReports(for: snapshot.anchorDate)
            if !cardReports.isEmpty {
                CreditCardMonthCards(
                    reports: cardReports,
                    onTransaction: { selectedTransaction = $0 }
                )
            }
        }
        if !snapshot.byCategory.isEmpty {
            WalletCategorySection(
                items: snapshot.byCategory,
                appeared: appeared,
                expandedCategories: $expandedCategories,
                onCategoryTap: { category in
                    selectedCategory = category
                },
                onTransactionTap: { entry in
                    selectedTransaction = entry
                },
                period: snapshot.period,
                anchorDate: snapshot.anchorDate
            )
        }
    }

    @ViewBuilder
    private var usdBtcActivityCardIfAvailable: some View {
        if walletPeriod == .year, reportsViewModel.showsUsdBtcEasterEgg {
            UsdBtcActivityCard {
                showingUsdBtcBacktest = true
            }
        }
    }

    private var segmentedPeriodPicker: some View {
        Picker("Period", selection: walletPeriodBinding) {
            ForEach(ReportsViewModel.WalletPeriod.allCases, id: \.self) { period in
                Text(period.rawValue).tag(period)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 240)
        .accessibilityElement(children: .contain)
        .simultaneousGesture(
            TapGesture(count: 2)
                .onEnded {
                    isRecenteringPager = true
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        reportsViewModel.jumpToCurrentPeriod()
                        selectedAnchor = reportsViewModel.currentAnchorDate()
                    }
                    DispatchQueue.main.async {
                        isRecenteringPager = false
                    }
                }
        )
    }

    private func handleAppear() {
        computePageAnchors()
        isRecenteringPager = true
        reportsViewModel.jumpToCurrentPeriod()
        selectedAnchor = reportsViewModel.currentAnchorDate()
        reportsViewModel.loadMonthlyReport()
        reportsViewModel.loadYearWrapReport()
        reportsViewModel.loadWeekReport()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            isRecenteringPager = false
            appeared = true
        }
    }

    private func handleAnchorChange(_ newValue: Date) {
        guard !isRecenteringPager else { return }
        let current = reportsViewModel.currentAnchorDate()
        guard !isSamePeriod(newValue, current) else { return }
        isRecenteringPager = true
        
        // Calculate the offset between current and new anchor
        var offset = 0
        let isForward = newValue > current
        var checkDate = current
        let maxIterations = 1000 // Safety limit
        
        for _ in 0..<maxIterations {
            let nextOffset = isForward ? offset + 1 : offset - 1
            checkDate = reportsViewModel.adjacentAnchorDate(offset: nextOffset)
            
            if isSamePeriod(checkDate, newValue) {
                offset = nextOffset
                break
            }
            
            if isForward ? checkDate > newValue : checkDate < newValue {
                break
            }
            
            offset = nextOffset
        }
        
        if offset != 0 {
            reportsViewModel.shiftPeriod(offset)
        }
        
        selectedAnchor = reportsViewModel.currentAnchorDate()
        DispatchQueue.main.async {
            isRecenteringPager = false
        }
    }

    private func handlePeriodChange() {
        computePageAnchors()
        isRecenteringPager = true
        reportsViewModel.jumpToCurrentPeriod()
        selectedAnchor = reportsViewModel.currentAnchorDate()
        DispatchQueue.main.async {
            isRecenteringPager = false
        }
    }

}

#Preview {
    let ctx = PersistenceController.shared.container.viewContext
    let vm = ReportsViewModel(context: ctx, bitcoinPriceService: .shared, creditCardManager: CreditCardManager())
    let accountVM = AccountViewModel(context: ctx)
    let billVM = BillViewModel(context: ctx, accountViewModel: accountVM)
    return NavigationStack {
        ReportsView()
            .environmentObject(vm)
            .environmentObject(BitcoinPriceService.shared)
            .environmentObject(accountVM)
            .environmentObject(CategoryManager())
            .environmentObject(billVM)
    }
}
