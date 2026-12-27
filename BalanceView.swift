import SwiftUI
import UIKit

private enum BalancePrivacy {
    static let placeholder = "$••••••"
}

/// Height of the three chip lines (13 / 26 / 13 with 2pt gaps) so paging does not resize the card.
private enum BalanceChipMetrics {
    static let pageHeight: CGFloat = {
        let title = UIFont.systemFont(ofSize: 13, weight: .medium).lineHeight
        let amountFont = UIFont.systemFont(ofSize: 26, weight: .bold)
        let amount: CGFloat
        if let rounded = amountFont.fontDescriptor.withDesign(.rounded) {
            amount = UIFont(descriptor: rounded, size: 26).lineHeight
        } else {
            amount = amountFont.lineHeight
        }
        let subtitle = UIFont.systemFont(ofSize: 13, weight: .regular).lineHeight
        return title + 4 + amount + 4 + subtitle
    }()
}

// MARK: - Main Balance View
struct BalanceView: View {
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var billViewModel: BillViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var categoryManager: CategoryManager
    @EnvironmentObject private var paycheckViewModel: PaycheckViewModel
    @EnvironmentObject private var appLockManager: AppLockManager
    @EnvironmentObject private var cardManager: CreditCardManager
    @State private var showingManageAccounts = false
    @State private var showingReports = ScreenshotLaunch.scene == "activity"
    @State private var showingAddAccount = false
    @State private var showingAccountDetail: Bool = false
    @State private var selectedAccount: Account?
    @State private var showInactiveAccounts = false
    @AppStorage("hideBalances") private var hideBalances = false
    @AppStorage("balancePropertyAndLoansExpanded") private var propertyAndLoansExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingTransfer = false
    @State private var currentAccountPage = 0
    @State private var propertyAccountPage = 0
    @State private var balanceChipPage = 0
    @State private var showingCreditCardList = false
    @State private var activityChartAppeared = false
    @State private var selectedRecentTransaction: LedgerEntry?
    @State private var recentTransactionRows: [LedgerEntry] = []
    
    var body: some View {
        NavigationStack {
            navigationContent
        }
        .hideTopScrollEdgeEffect()
    }
    
    private var navigationContent: some View {
        balanceLifecycle(balancePresentations(balanceScroll))
    }

    private var balanceScroll: some View {
        ScrollView {
            VStack(spacing: 20) {
                if accountViewModel.accounts.isEmpty {
                    CloudSyncStatusLabel()
                    emptyStateView
                } else {
                    VStack(spacing: 14) {
                        summaryGrid
                        if !cashChipAccounts.isEmpty {
                            accountsSection
                        }
                        if !propertyAndLoanAccounts.isEmpty {
                            propertyAndLoansSection
                        }
                        if cashChipAccounts.isEmpty {
                            CloudSyncStatusLabel(alignment: .trailing)
                        }
                        LedgerScopeChip(scope: scopeBinding, compact: true)
                            .padding(.top, 2)
                    }
                    recentTransactionsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .background(DashboardBackground())
        .refreshable {
            await CloudSyncService.shared.syncFromUser(
                context: PersistenceController.shared.container.viewContext
            )
        }
        .floatingPageTitle("Balance")
        .toolbar {
            DashboardPageTitle(title: "Balance")
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                addButton
                transferButton
                menuButton
            }
        }
    }

    private func balancePresentations<Content: View>(_ content: Content) -> some View {
        content
            .sheet(isPresented: $showingManageAccounts) {
                ManageAccountsView()
                    .environmentObject(accountViewModel)
                    .environmentObject(billViewModel)
                    .environmentObject(paycheckViewModel)
                    .environmentObject(appLockManager)
                    .environmentObject(categoryManager)
                    .environmentObject(cardManager)
            }
            .sheet(isPresented: $showingAddAccount) {
                AccountEditorSheet(account: nil) { result in
                    accountViewModel.saveAccount(result, existing: nil)
                }
                .environmentObject(bitcoinPriceService)
            }
            .sheet(isPresented: $showingTransfer) {
                TransferPickerSheet()
                    .environmentObject(accountViewModel)
                    .environmentObject(bitcoinPriceService)
            }
            .navigationDestination(isPresented: $showingReports) {
                ReportsView()
                    .environmentObject(accountViewModel)
                    .environmentObject(bitcoinPriceService)
                    .environmentObject(reportsViewModel)
                    .environmentObject(categoryManager)
                    .environmentObject(billViewModel)
            }
            .navigationDestination(isPresented: $showingAccountDetail) {
                if let account = selectedAccount {
                    AccountDetailView(account: account)
                        .environmentObject(accountViewModel)
                        .environmentObject(bitcoinPriceService)
                        .environmentObject(categoryManager)
                        .environmentObject(billViewModel)
                        .environmentObject(reportsViewModel)
                }
            }
            .navigationDestination(isPresented: $showingCreditCardList) {
                CreditCardsListView(accounts: inScopeCreditAccounts)
            }
            .sheet(item: Binding(
                get: { selectedRecentTransaction.map { LedgerEntrySheetItem($0) } },
                set: { selectedRecentTransaction = $0?.entry }
            )) { item in
                TransactionEditorSheet(entry: item.entry)
                    .environmentObject(accountViewModel)
                    .environmentObject(bitcoinPriceService)
                    .environmentObject(categoryManager)
            }
    }

    private func balanceLifecycle<Content: View>(_ content: Content) -> some View {
        content
            .onAppear {
                accountViewModel.fetchAccounts()
                reloadRecentTransactions()
                #if DEBUG
                if ScreenshotLaunch.scene == "account" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        if let account = visibleAccounts.first {
                            selectedAccount = account
                            showingAccountDetail = true
                        }
                    }
                }
                #endif
            }
            .task {
                if reportsViewModel.hasActiveBitcoinDigitalWallet {
                    await reportsViewModel.loadUsdBtcReport()
                }
            }
            .onChange(of: showingAddAccount) { _, isPresented in
                // Refresh accounts when the add account sheet is dismissed
                if !isPresented {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        accountViewModel.fetchAccounts()
                    }
                }
            }
            .onChange(of: showingManageAccounts) { _, isPresented in
                // Refresh accounts when the manage accounts sheet is dismissed
                if !isPresented {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        accountViewModel.fetchAccounts()
                    }
                }
            }
            .onChange(of: reportsViewModel.ledgerScope) { _, _ in
                currentAccountPage = 0
                propertyAccountPage = 0
                reloadRecentTransactions()
            }
            .onChange(of: cashChipAccounts.count) { _, _ in
                clampAccountPage()
            }
            .onChange(of: propertyAndLoanAccounts.count) { _, _ in
                clampPropertyPage()
            }
            .onChange(of: inScopeCreditAccounts.count) { _, _ in
                clampBalanceChipPage()
            }
            .onChange(of: showInactiveAccounts) { _, _ in
                reloadRecentTransactions()
            }
            .onChange(of: accountViewModel.ledgerRevision) { _, _ in
                reloadRecentTransactions()
            }
            .onChange(of: accountViewModel.accounts.count) { _, _ in
                reloadRecentTransactions()
            }
    }
    
    // MARK: - Toolbar Buttons
    
    private var addButton: some View {
        Button {
            showingAddAccount = true
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.title2)
        }
        .accessibilityLabel("Add Account")
    }

    private var transferButton: some View {
        Button {
            showingTransfer = true
        } label: {
            Image(systemName: "arrow.left.arrow.right")
                .font(.title2)
        }
        .accessibilityLabel("Transfer")
        .disabled(visibleAccounts.count < 2)
    }
    
    private var menuButton: some View {
        Menu {
            Button {
                showingManageAccounts = true
            } label: {
                Label("Manage Accounts", systemImage: "building.columns")
            }

            Button {
                withAnimation {
                    showInactiveAccounts.toggle()
                    currentAccountPage = 0
                    propertyAccountPage = 0
                }
            } label: {
                Label(
                    showInactiveAccounts ? "Hide Inactive Accounts" : "Show Inactive Accounts",
                    systemImage: showInactiveAccounts ? "eye.slash" : "eye"
                )
            }
            .disabled(!hasInactiveAccounts && !showInactiveAccounts)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title2)
        }
        .accessibilityLabel("More")
    }
    
    // MARK: - Empty State
    
    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Text("Add accounts to track balances and transactions.")
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 40)
        }
    }
    
    // MARK: - Summary Chip Cards

    private var scopeBinding: Binding<LedgerScope> {
        Binding(
            get: { reportsViewModel.ledgerScope },
            set: { reportsViewModel.setLedgerScope($0) }
        )
    }

    private var summaryGrid: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow(alignment: .top) {
                currentBalanceChip
                periodActivityChip
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                activityChartAppeared = true
            }
        }
    }

    private var currentBalanceChip: some View {
        ChipCard(verticalPadding: 14, horizontalPadding: 14, fillHeight: true, prominent: true) {
            VStack(spacing: 8) {
                TabView(selection: $balanceChipPage) {
                    currentBalancePage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .tag(0)
                    if !inScopeCreditAccounts.isEmpty {
                        creditCardsPage
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .contentShape(Rectangle())
                            .simultaneousGesture(TapGesture().onEnded { openCreditCards() })
                            .tag(1)
                    }
                    netWorthPage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: BalanceChipMetrics.pageHeight)
                balanceChipPageDots
            }
        }
    }

    private var currentBalancePage: some View {
        VStack(alignment: .leading, spacing: 4) {
            FittedChipLine(
                text: "Current Balance",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .white.opacity(0.78)
            )

            Button {
                toggleBalancePrivacy()
            } label: {
                FittedChipLine(
                    text: displayedTotalBalance,
                    maxSize: 26,
                    minSize: 13,
                    weight: .bold,
                    color: .white,
                    design: .rounded
                )
                .contentTransition(.opacity)
                .privacySensitive()
            }
            .buttonStyle(.plain)

            FittedChipLine(
                text: balanceChipSubtitle,
                maxSize: 13,
                minSize: 10,
                weight: .regular,
                color: .white.opacity(0.78)
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(currentBalanceAccessibilityLabel)
        .accessibilityHint("Shows or hides current balance")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleBalancePrivacy() }
    }

    private var creditCardsPage: some View {
        VStack(alignment: .leading, spacing: 4) {
            FittedChipLine(
                text: "Credit Cards",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .white.opacity(0.78)
            )

            FittedChipLine(
                text: displayedCreditOwed,
                maxSize: 26,
                minSize: 13,
                weight: .bold,
                color: .white,
                design: .rounded
            )
            .contentTransition(.opacity)
            .privacySensitive()

            FittedChipLine(
                text: creditCardsSubtitle,
                maxSize: 13,
                minSize: 10,
                weight: .regular,
                color: .white.opacity(0.78)
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(creditCardsAccessibilityLabel)
        .accessibilityHint(inScopeCreditAccounts.count == 1 ? "Opens credit card" : "Opens credit cards")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openCreditCards() }
    }

    private var netWorthPage: some View {
        VStack(alignment: .leading, spacing: 4) {
            FittedChipLine(
                text: "Net Worth",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .white.opacity(0.78)
            )

            Button {
                toggleBalancePrivacy()
            } label: {
                FittedChipLine(
                    text: displayedNetWorth,
                    maxSize: 26,
                    minSize: 13,
                    weight: .bold,
                    color: .white,
                    design: .rounded
                )
                .contentTransition(.opacity)
                .privacySensitive()
            }
            .buttonStyle(.plain)

            FittedChipLine(
                text: netWorthSubtitle,
                maxSize: 13,
                minSize: 10,
                weight: .regular,
                color: .white.opacity(0.78)
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(netWorthAccessibilityLabel)
        .accessibilityHint("Shows or hides balances")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleBalancePrivacy() }
    }

    private var balanceChipPageDots: some View {
        HStack(spacing: 5) {
            ForEach(balanceChipPageTags, id: \.self) { tag in
                Circle()
                    .fill(tag == balanceChipPage ? Color.white : Color.white.opacity(0.35))
                    .frame(width: 5, height: 5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var periodActivityChip: some View {
        Button {
            showingReports = true
        } label: {
            ChipCard(verticalPadding: 14, horizontalPadding: 14, fillHeight: true) {
                VStack(alignment: .leading, spacing: 4) {
                    FittedChipLine(
                        text: activityChipTitle,
                        maxSize: 13,
                        minSize: 10,
                        weight: .medium,
                        color: .secondary
                    )

                    FittedChipLine(
                        text: activityChipSpendingText,
                        maxSize: 20,
                        minSize: 12,
                        weight: .bold,
                        design: .rounded
                    )
                    .privacySensitive()

                    CompactWalletStackedCategoryBarChart(
                        period: activityPeriod,
                        appeared: activityChartAppeared
                    )
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activityAccessibilityLabel)
    }
    
    // MARK: - Accounts Section
    
    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    accountsTitle
                    Spacer(minLength: 4)
                    if accountPagerTotalPages > 1 {
                        pageDots(total: accountPagerTotalPages, selected: currentAccountPage)
                    }
                    CloudSyncStatusLabel(alignment: .trailing)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        accountsTitle
                        Spacer(minLength: 4)
                        CloudSyncStatusLabel(alignment: .trailing)
                    }
                    if accountPagerTotalPages > 1 {
                        pageDots(total: accountPagerTotalPages, selected: currentAccountPage)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            accountChipPager(accounts: cashChipAccounts, page: $currentAccountPage)
        }
        .padding(.top, 6)
    }

    private var accountsTitle: some View {
        Text("Accounts")
            .font(.title3.weight(.semibold))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }

    private var propertyAndLoansTotal: Decimal {
        BalanceMath.netWorth(accounts: propertyAndLoanAccounts.map { account in
            BalanceMath.NetWorthAccount(
                type: account.type,
                balance: usdLedgerBalance(for: account),
                isHidden: account.isHiddenFlag
            )
        })
    }

    private var propertyAndLoansSummary: String {
        hideBalances
            ? BalancePrivacy.placeholder
            : propertyAndLoansTotal.formatted(.currency(code: "USD"))
    }

    private var propertyAndLoansSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                HapticManager.shared.buttonTapped()
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                    propertyAndLoansExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            propertyAndLoansTitle
                            if !propertyAndLoansExpanded {
                                propertyAndLoansSummaryText
                            }
                        }
                        Spacer(minLength: 4)
                    } else {
                        propertyAndLoansTitle
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        if !propertyAndLoansExpanded {
                            propertyAndLoansSummaryText
                        } else if propertyPagerTotalPages > 1 {
                            pageDots(total: propertyPagerTotalPages, selected: propertyAccountPage)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(propertyAndLoansExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(DashboardCardBackground(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Property & Loans")
            .accessibilityValue(
                propertyAndLoansExpanded
                    ? "Expanded"
                    : "Collapsed, net \(hideBalances ? "hidden" : propertyAndLoansSummary)"
            )
            .accessibilityHint(propertyAndLoansExpanded ? "Collapses property and loans" : "Expands property and loans")
            .accessibilityAddTraits(.isHeader)

            if propertyAndLoansExpanded {
                accountChipPager(accounts: propertyAndLoanAccounts, page: $propertyAccountPage)
                    .transition(.opacity)
                if dynamicTypeSize.isAccessibilitySize && propertyPagerTotalPages > 1 {
                    pageDots(total: propertyPagerTotalPages, selected: propertyAccountPage)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, cashChipAccounts.isEmpty ? 4 : 0)
    }

    private var propertyAndLoansTitle: some View {
        Text("Property & Loans")
            .font(.headline)
            .foregroundStyle(.primary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
    }

    private var propertyAndLoansSummaryText: some View {
        Text(propertyAndLoansSummary)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .privacySensitive()
    }

    private func pageDots(total: Int, selected: Int) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index == selected ? Color.primary : Color.secondary.opacity(0.3))
                    .frame(width: 6, height: 6)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(selected + 1) of \(total)")
    }

    private func accountGrid(_ accounts: [Account]) -> some View {
        LazyVGrid(columns: [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ], alignment: .leading, spacing: AccountChipLayout.spacing) {
            ForEach(accounts, id: \.objectID) { account in
                AccountChipCard(account: account) {
                    selectedAccount = account
                    showingAccountDetail = true
                }
            }
            if accounts.count % 2 == 1 {
                Color.clear
                    .frame(height: AccountChipLayout.height)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func accountChipPager(accounts: [Account], page: Binding<Int>) -> some View {
        let accountsPerPage = 4
        let totalPages = pagerTotalPages(for: accounts.count)
        let selectedPage = min(max(page.wrappedValue, 0), max(totalPages - 1, 0))
        let selectedCount = max(0, min(accountsPerPage, accounts.count - selectedPage * accountsPerPage))

        if accounts.isEmpty {
            Text("No accounts to display")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .padding(.vertical, 20)
        } else if totalPages == 1 {
            accountGrid(accounts)
        } else {
            TabView(selection: page) {
                ForEach(0..<totalPages, id: \.self) { pageIndex in
                    let startIndex = pageIndex * accountsPerPage
                    let endIndex = min(startIndex + accountsPerPage, accounts.count)
                    accountGrid(Array(accounts[startIndex..<endIndex]))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .tag(pageIndex)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: AccountChipLayout.height(for: selectedCount))
            .clipped()
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selectedCount > 2)
        }
    }
    
    private var visibleAccounts: [Account] {
        let filtered = showInactiveAccounts
            ? accountViewModel.accounts
            : accountViewModel.accounts.filter { !$0.isHiddenFlag }
        let scoped = filtered.filter { reportsViewModel.ledgerScope.matches($0.accountScope) }
        
        return scoped.sorted { account1, account2 in
            if account1.order != account2.order {
                return account1.order < account2.order
            }
            if let date1 = account1.createdAt, let date2 = account2.createdAt {
                return date1 < date2
            }
            return false
        }
    }
    
    // MARK: - Recent Transactions Section
    
    private var recentTransactionsSection: some View {
        let transactions = recentTransactionRows.filter { $0.account != nil }
        return Group {
            if !transactions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Recent")
                        .font(.title3.weight(.semibold))
                    
                    VStack(spacing: 0) {
                        ForEach(Array(transactions.enumerated()), id: \.element.objectID) { index, entry in
                            if let account = entry.account {
                                if index > 0 {
                                    Divider()
                                        .padding(.horizontal, 14)
                                }
                                TransactionRow(
                                    entry: entry,
                                    account: account,
                                    showsRunningBalance: false,
                                    showsAccountInSubtitle: true,
                                    showsReconcileControl: false,
                                    comfortable: true,
                                    onReconcile: { entry in
                                        HapticManager.shared.buttonTapped()
                                        selectedRecentTransaction = entry
                                    }
                                ) {
                                    HapticManager.shared.buttonTapped()
                                    selectedRecentTransaction = entry
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                    }
                    .background(DashboardCardBackground())
                }
            }
        }
    }
    
    // MARK: - Computed Properties
    
    private var hasInactiveAccounts: Bool {
        accountViewModel.accounts.contains { $0.isHiddenFlag }
    }
    
    private var activityAccessibilityLabel: String {
        "\(activityChipTitle). Opens reports."
    }

    private var activityChipTitle: String {
        switch activityPeriod {
        case .week: return "Weekly Activity"
        case .month: return "Monthly Activity"
        case .year: return "Yearly Activity"
        }
    }

    private var displayedTotalBalance: String {
        hideBalances
            ? BalancePrivacy.placeholder
            : totalBalance.formatted(.currency(code: "USD"))
    }

    private var activityChipSpendingText: String {
        periodSpendingTotal.formatted(.currency(code: "USD"))
    }

    private var periodSpendingTotal: Decimal {
        reportsViewModel.ensureBalanceActivityCache()
        return reportsViewModel.balancePeriodSpending
    }

    private var balanceChipSubtitle: String {
        let count = currentBalanceAccounts.count
        if count == 0 { return "No accounts" }
        return "\(count) Account\(count == 1 ? "" : "s")"
    }

    private var currentBalanceAccounts: [Account] {
        accountViewModel.accounts.filter { account in
            !account.isHiddenFlag
                && reportsViewModel.ledgerScope.matches(account.accountScope)
                && AccountClassification.countsTowardCashFlow(account.type)
        }
    }

    private var cashChipAccounts: [Account] {
        visibleAccounts.filter { account in
            !AccountClassification.isLongTermAsset(account.type)
                && !AccountClassification.isLongTermLiability(account.type)
        }
    }

    private var propertyAndLoanAccounts: [Account] {
        visibleAccounts.filter { account in
            AccountClassification.isLongTermAsset(account.type)
                || AccountClassification.isLongTermLiability(account.type)
        }
    }

    private var netWorthAccounts: [Account] {
        accountViewModel.accounts.filter { account in
            !account.isHiddenFlag && reportsViewModel.ledgerScope.matches(account.accountScope)
        }
    }

    private var netWorthTotal: Decimal {
        BalanceMath.netWorth(accounts: netWorthAccounts.map { account in
            BalanceMath.NetWorthAccount(
                type: account.type,
                balance: usdLedgerBalance(for: account),
                isHidden: account.isHiddenFlag
            )
        })
    }

    private var displayedNetWorth: String {
        hideBalances
            ? BalancePrivacy.placeholder
            : netWorthTotal.formatted(.currency(code: "USD"))
    }

    private var netWorthSubtitle: String {
        reportsViewModel.ledgerScope.title
    }

    private var netWorthAccessibilityLabel: String {
        if hideBalances {
            return "Net worth hidden"
        }
        let amount = netWorthTotal.formatted(.currency(code: "USD"))
        return "Net worth \(amount), \(netWorthSubtitle)"
    }

    private var balanceChipPageTags: [Int] {
        var tags = [0]
        if !inScopeCreditAccounts.isEmpty {
            tags.append(1)
        }
        tags.append(2)
        return tags
    }

    private var inScopeCreditAccounts: [Account] {
        visibleAccounts.filter { account in
            !account.isHiddenFlag && ActivityLedgerRules.isCreditAccount(account.type)
        }
    }
    
    private var totalBalance: Decimal {
        currentBalanceAccounts.reduce(Decimal.zero) { partial, account in
            partial + usdLedgerBalance(for: account)
        }
    }

    private var creditOwedTotal: Decimal {
        inScopeCreditAccounts.reduce(Decimal.zero) { partial, account in
            partial + CreditCardTotals.owed(balance: usdLedgerBalance(for: account))
        }
    }

    /// Utilization ignores in-scope cards whose credit limit is missing, zero, or negative.
    private var creditUtilizationTotals: (owed: Decimal, combinedLimit: Decimal) {
        CreditCardTotals.utilizationTotals(
            from: inScopeCreditAccounts.map { account in
                (
                    owed: CreditCardTotals.owed(balance: usdLedgerBalance(for: account)),
                    creditLimit: account.creditLimitDecimal
                )
            }
        )
    }

    private var combinedCreditLimit: Decimal {
        creditUtilizationTotals.combinedLimit
    }

    private var creditCardsSubtitle: String {
        CreditCardTotals.subtitle(
            owed: creditUtilizationTotals.owed,
            combinedLimit: combinedCreditLimit,
            cardCount: inScopeCreditAccounts.count
        )
    }

    private var displayedCreditOwed: String {
        hideBalances
            ? BalancePrivacy.placeholder
            : creditOwedTotal.formatted(.currency(code: "USD"))
    }

    private func usdLedgerBalance(for account: Account) -> Decimal {
        let balance = accountViewModel.totalBalance(for: account)
        if account.currencyCode == "BTC" {
            return bitcoinPriceService.convertBTCToUSD(balance)
        }
        return balance
    }

    private func toggleBalancePrivacy() {
        HapticManager.shared.buttonTapped()
        withAnimation(.easeInOut(duration: 0.2)) {
            hideBalances.toggle()
        }
    }

    private func openCreditCards() {
        guard !inScopeCreditAccounts.isEmpty else { return }
        HapticManager.shared.buttonTapped()
        if inScopeCreditAccounts.count == 1, let card = inScopeCreditAccounts.first {
            selectedAccount = card
            showingAccountDetail = true
        } else {
            showingCreditCardList = true
        }
    }

    private var currentBalanceAccessibilityLabel: String {
        if hideBalances {
            return "Current balance hidden"
        }
        let amount = totalBalance.formatted(.currency(code: "USD"))
        return "Current balance \(amount), \(balanceChipSubtitle)"
    }

    private var creditCardsAccessibilityLabel: String {
        if hideBalances {
            return "Credit cards, balances hidden"
        }
        let amount = creditOwedTotal.formatted(.currency(code: "USD"))
        if combinedCreditLimit > 0 {
            return "Credit cards, \(amount) owed, \(creditCardsSubtitle)"
        }
        let count = inScopeCreditAccounts.count
        let noun = count == 1 ? "card" : "cards"
        return "Credit cards, \(amount) owed, \(count) \(noun)"
    }
    
    private var activityPeriod: ReportsViewModel.WalletPeriod {
        reportsViewModel.lastUsedWalletPeriod
    }
    
    private var accountPagerTotalPages: Int {
        pagerTotalPages(for: cashChipAccounts.count)
    }

    private var propertyPagerTotalPages: Int {
        pagerTotalPages(for: propertyAndLoanAccounts.count)
    }

    private func pagerTotalPages(for count: Int) -> Int {
        let accountsPerPage = 4
        guard count > 0 else { return 0 }
        return (count + accountsPerPage - 1) / accountsPerPage
    }

    private func clampAccountPage() {
        let totalPages = accountPagerTotalPages
        if currentAccountPage >= totalPages {
            currentAccountPage = max(totalPages - 1, 0)
        }
    }

    private func clampPropertyPage() {
        let totalPages = propertyPagerTotalPages
        if propertyAccountPage >= totalPages {
            propertyAccountPage = max(totalPages - 1, 0)
        }
    }

    private func clampBalanceChipPage() {
        if !balanceChipPageTags.contains(balanceChipPage) {
            balanceChipPage = 0
        }
    }

    private func reloadRecentTransactions() {
        recentTransactionRows = accountViewModel.recentTransactions(
            limit: 5,
            daysBack: 30,
            scope: reportsViewModel.ledgerScope,
            includeHidden: showInactiveAccounts
        )
    }

}

// MARK: - Chip Card Component

/// One line of chip text that uses the largest font that still fits the available width.
/// Display amounts use proportional lining figures (SF default) so pairs like "11" don’t
/// pick up the extra side-bearing that tabular/`monospacedDigit` figures add.
private struct FittedChipLine: View {
    let text: String
    var maxSize: CGFloat
    var minSize: CGFloat
    var weight: Font.Weight
    var color: Color = .primary
    var design: Font.Design = .default

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(candidateSizes, id: \.self) { size in
                line(size: size)
                    .fixedSize(horizontal: true, vertical: false)
            }
            line(size: minSize)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var candidateSizes: [CGFloat] {
        stride(from: maxSize, through: minSize, by: -1).map { $0 }
    }

    private func line(size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight, design: design))
            .foregroundStyle(color)
            .lineLimit(1)
            .allowsTightening(true)
    }
}

private struct ChipCard<Content: View>: View {
    var verticalPadding: CGFloat = 16
    var horizontalPadding: CGFloat = 16
    var fillHeight: Bool = false
    var prominent: Bool = false
    @ViewBuilder let content: Content
    
    var body: some View {
        content
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(DashboardCardBackground(prominent: prominent))
    }
}

// MARK: - Account Chip Card

private enum AccountChipLayout {
    static let height: CGFloat = 84
    static let spacing: CGFloat = 12
    static func height(for count: Int) -> CGFloat {
        count > 2 ? height * 2 + spacing : height
    }
}

private struct AccountChipCard: View {
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    let account: Account
    let onTap: () -> Void

    private var prefersBitcoin: Bool {
        account.currencyCode == "BTC"
            && AccountCurrencyPreference.prefersBitcoin(for: account.id)
    }

    private var ledgerBalance: Decimal {
        accountViewModel.totalBalance(for: account)
    }

    private var usdBalance: Decimal {
        if account.currencyCode == "BTC" {
            return bitcoinPriceService.convertBTCToUSD(ledgerBalance)
        }
        return ledgerBalance
    }

    private var balanceColor: Color {
        if prefersBitcoin {
            return .white
        }
        return usdBalance < 0 ? Color(red: 1.0, green: 0.45, blue: 0.45) : .white
    }

    private var bitcoinPrimaryText: String {
        let btc = ledgerBalance
        let format = account.btcDisplayFormat ?? "sats"
        let body = MoneyFormatting.displayString(forBTC: abs(btc), displayFormat: format)
        let sign = btc < 0 ? "-" : ""
        if format == "sats" {
            return "\(sign)\(body) sats"
        }
        return "\(sign)₿\(body)"
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                FittedChipLine(
                    text: displayedBalance,
                    maxSize: 24,
                    minSize: 13,
                    weight: .bold,
                    color: balanceColor,
                    design: .rounded
                )
                .privacySensitive()

                HStack(spacing: 4) {
                    FittedChipLine(
                        text: account.name ?? "Account",
                        maxSize: 13,
                        minSize: 10,
                        weight: .medium,
                        color: .white.opacity(0.9)
                    )
                    if account.isHiddenFlag {
                        Image(systemName: "eye.slash")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.8))
                    }
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(accountGradient)
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.30), .white.opacity(0.06)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    }
            )
        }
        .buttonStyle(AccountCardButtonStyle())
        .frame(height: AccountChipLayout.height)
        .opacity(account.isHiddenFlag ? 0.7 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityBalanceLabel)
    }

    private var displayedBalance: String {
        if prefersBitcoin {
            return bitcoinPrimaryText
        }
        return formatUSD(usdBalance)
    }

    private var accessibilityBalanceLabel: String {
        let name = account.name ?? "Account"
        return "\(name), \(displayedBalance)"
    }

    private var accountGradient: LinearGradient {
        let variation = Double((account.name ?? "").unicodeScalars.reduce(0) { $0 + Int($1.value) } % 20) / 100.0

        return LinearGradient(
            colors: [
                Color(red: 0.08, green: 0.40 - variation * 0.25, blue: 0.80 - variation * 0.20),
                Color(red: 0.05, green: 0.23, blue: 0.53)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func formatUSD(_ balance: Decimal) -> String {
        AccountChipMoney.usd.string(from: balance as NSDecimalNumber) ?? "$\(balance)"
    }
}

private struct AccountCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private enum AccountChipMoney {
    static let usd: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.currencySymbol = "$"
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        return formatter
    }()
}

private struct CreditCardsListView: View {
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var categoryManager: CategoryManager
    @EnvironmentObject private var billViewModel: BillViewModel
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @AppStorage("hideBalances") private var hideBalances = false
    let accounts: [Account]

    var body: some View {
        List {
            ForEach(accounts, id: \.objectID) { account in
                NavigationLink {
                    AccountDetailView(account: account)
                        .environmentObject(accountViewModel)
                        .environmentObject(bitcoinPriceService)
                        .environmentObject(categoryManager)
                        .environmentObject(billViewModel)
                        .environmentObject(reportsViewModel)
                } label: {
                    HStack {
                        Image(systemName: "creditcard")
                            .foregroundStyle(.green)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name ?? "Account")
                                .font(.body)
                            Text(account.type?.capitalized ?? "Credit")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(owedText(for: account))
                            .font(.body.weight(.semibold))
                            .privacySensitive()
                    }
                }
            }
        }
        .navigationTitle("Credit Cards")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func owedText(for account: Account) -> String {
        if hideBalances { return BalancePrivacy.placeholder }
        let balance = accountViewModel.totalBalance(for: account)
        let usd = account.currencyCode == "BTC"
            ? bitcoinPriceService.convertBTCToUSD(balance)
            : balance
        return CreditCardTotals.owed(balance: usd).formatted(.currency(code: "USD"))
    }
}

