import SwiftUI
import UIKit

enum BalancePrivacy {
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
    @AppStorage("balanceAccountsView") private var balanceAccountsView = "list"
    @AppStorage("balancePropertyAndLoansExpanded") private var propertyAndLoansExpanded = false
    @AppStorage("balanceGroup.cash.expanded") private var cashGroupExpanded = true
    @AppStorage("balanceGroup.investmentsAndBitcoin.expanded") private var investmentsGroupExpanded = true
    @AppStorage("balanceGroup.debt.expanded") private var debtGroupExpanded = false
    @AppStorage("balanceGroup.property.expanded") private var propertyGroupExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingTransfer = false
    @State private var currentAccountPage = 0
    @State private var propertyAccountPage = 0
    @State private var balanceChipPage = 0
    @State private var showingCreditCardList = false
    @State private var showingAllTransactions = false
    @State private var activityChartAppeared = false
    @State private var selectedRecentTransaction: LedgerEntry?
    @State private var recentTransactionRows: [LedgerEntry] = []
    @State private var cashShowsAllAccounts = false
    @State private var investmentsShowsAllAccounts = false
    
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
            VStack(spacing: 12) {
                if accountViewModel.accounts.isEmpty {
                    CloudSyncStatusLabel()
                    emptyStateView
                } else {
                    LedgerScopeChip(scope: scopeBinding, compact: true)
                    summaryGrid
                    accountsHeader
                    if visibleAccounts.isEmpty {
                        scopeEmptyState
                    } else if showsAccountChips {
                        chipsAccountsContent
                    } else {
                        listAccountsContent
                    }
                    recentTransactionsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 36)
        }
        .safeAreaPadding(.bottom, 28)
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
            .navigationDestination(isPresented: $showingAllTransactions) {
                BalanceAllTransactionsView(
                    scope: reportsViewModel.ledgerScope,
                    includeHidden: showInactiveAccounts,
                    onSelect: { entry in
                        selectedRecentTransaction = entry
                    }
                )
                .environmentObject(accountViewModel)
                .environmentObject(bitcoinPriceService)
                .environmentObject(categoryManager)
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
                cashShowsAllAccounts = false
                investmentsShowsAllAccounts = false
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

    private var scopeEmptyState: some View {
        Text(scopeEmptyMessage)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }

    private var scopeEmptyMessage: String {
        switch reportsViewModel.ledgerScope {
        case .all:
            return "No accounts to display."
        case .personal:
            return "No personal accounts."
        case .business:
            return "No business accounts."
        }
    }
    
    // MARK: - Summary Chip Cards

    private var scopeBinding: Binding<LedgerScope> {
        Binding(
            get: { reportsViewModel.ledgerScope },
            set: { reportsViewModel.setLedgerScope($0) }
        )
    }

    private var showsAccountChips: Bool {
        balanceAccountsView == "chips"
    }

    private var accountsViewBinding: Binding<String> {
        Binding(
            get: { showsAccountChips ? "chips" : "list" },
            set: { balanceAccountsView = $0 == "chips" ? "chips" : "list" }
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
        ChipCard(verticalPadding: 12, horizontalPadding: 14, fillHeight: true, prominent: true) {
            VStack(spacing: 8) {
                TabView(selection: $balanceChipPage) {
                    currentBalancePage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .tag(0)
                    if !inScopeCreditAccounts.isEmpty {
                        creditCardsPage
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            .contentShape(Rectangle())
                            .onTapGesture { openCreditCards() }
                            .tag(1)
                    }
                    netWorthPage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: BalanceChipMetrics.pageHeight)
                balanceChipPageDots
            }
        }
    }

    private var currentBalancePage: some View {
        VStack(alignment: .center, spacing: 4) {
            FittedChipLine(
                text: "Current Balance",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .white.opacity(0.78),
                alignment: .center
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
                    design: .rounded,
                    alignment: .center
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
                color: .white.opacity(0.78),
                alignment: .center
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(currentBalanceAccessibilityLabel)
        .accessibilityHint("Shows or hides current balance")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleBalancePrivacy() }
    }

    private var creditCardsPage: some View {
        VStack(alignment: .center, spacing: 4) {
            FittedChipLine(
                text: "Credit Cards",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .white.opacity(0.78),
                alignment: .center
            )

            Button {
                toggleBalancePrivacy()
            } label: {
                FittedChipLine(
                    text: displayedCreditOwed,
                    maxSize: 26,
                    minSize: 13,
                    weight: .bold,
                    color: .white,
                    design: .rounded,
                    alignment: .center
                )
                .contentTransition(.opacity)
                .privacySensitive()
            }
            .buttonStyle(.plain)

            FittedChipLine(
                text: displayedCreditCardsSubtitle,
                maxSize: 13,
                minSize: 10,
                weight: .regular,
                color: .white.opacity(0.78),
                alignment: .center
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(creditCardsAccessibilityLabel)
        .accessibilityHint(inScopeCreditAccounts.count == 1 ? "Opens credit card" : "Opens credit cards")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openCreditCards() }
        .accessibilityAction(named: hideBalances ? "Show balances" : "Hide balances") {
            toggleBalancePrivacy()
        }
    }

    private var netWorthPage: some View {
        VStack(alignment: .center, spacing: 4) {
            FittedChipLine(
                text: "Net Worth",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .white.opacity(0.78),
                alignment: .center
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
                    design: .rounded,
                    alignment: .center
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
                color: .white.opacity(0.78),
                alignment: .center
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
            ChipCard(verticalPadding: 12, horizontalPadding: 14, fillHeight: true) {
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
                        appeared: activityChartAppeared,
                        redactsValues: hideBalances
                    )
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activityAccessibilityLabel)
    }
    
    // MARK: - Accounts Section

    private var accountsHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                accountsTitle
                CloudSyncStatusLabel(alignment: .center)
                    .frame(maxWidth: .infinity)
                accountsViewPicker
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    accountsTitle
                    CloudSyncStatusLabel(alignment: .center)
                        .frame(maxWidth: .infinity)
                }
                accountsViewPicker
            }
        }
        .padding(.top, 2)
    }

    private var accountsViewPicker: some View {
        Picker("Accounts view", selection: accountsViewBinding) {
            Text("List").tag("list")
            Text("Chips").tag("chips")
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .frame(maxWidth: 148)
        .accessibilityLabel("Accounts view")
    }
    
    private var chipsAccountsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !cashChipAccounts.isEmpty {
                accountsSection
            }
            if !propertyAndLoanAccounts.isEmpty {
                propertyAndLoansSection
            }
        }
    }

    private var listAccountsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(listAccountGroups, id: \.group.id) { item in
                listGroupSection(group: item.group, accounts: item.accounts)
            }
        }
    }

    private var listAccountGroups: [(group: BalanceAccountGroup, accounts: [Account])] {
        var buckets: [BalanceAccountGroup: [Account]] = [:]
        for account in visibleAccounts {
            let group = BalanceAccountGrouping.group(type: account.type, currencyCode: account.currencyCode)
            buckets[group, default: []].append(account)
        }
        return BalanceAccountGroup.allCases.compactMap { group in
            guard let accounts = buckets[group], !accounts.isEmpty else { return nil }
            return (group, accounts)
        }
    }

    private func listGroupSection(group: BalanceAccountGroup, accounts: [Account]) -> some View {
        let expanded = isGroupExpanded(group)
        let previewLimit = group.previewLimit
        let showsAll = groupShowsAll(group)
        let visibleRows: [Account] = {
            guard expanded, let previewLimit, !showsAll, accounts.count > previewLimit else {
                return expanded ? accounts : []
            }
            return Array(accounts.prefix(previewLimit))
        }()
        let hiddenCount = max(0, accounts.count - (previewLimit ?? accounts.count))
        let total = listGroupTotal(group: group, accounts: accounts)
        let totalText = hideBalances ? BalancePrivacy.placeholder : total.formatted(.currency(code: "USD"))

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                HapticManager.shared.buttonTapped()
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                    setGroupExpanded(group, !expanded)
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        if !expanded {
                            Text("\(accounts.count) Account\(accounts.count == 1 ? "" : "s")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Text(totalText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(total < 0 && !hideBalances ? Color.red : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .privacySensitive()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(group.title)
            .accessibilityValue(
                expanded
                    ? "Expanded, \(hideBalances ? "total hidden" : totalText)"
                    : "Collapsed, \(accounts.count) accounts, \(hideBalances ? "total hidden" : totalText)"
            )
            .accessibilityHint(expanded ? "Collapses this group" : "Expands this group")
            .accessibilityAddTraits(.isHeader)

            if expanded {
                ForEach(Array(visibleRows.enumerated()), id: \.element.objectID) { index, account in
                    Divider()
                        .padding(.leading, 54)
                    BalanceAccountListRow(account: account, hideBalances: hideBalances) {
                        selectedAccount = account
                        showingAccountDetail = true
                    }
                }

                if let previewLimit, accounts.count > previewLimit {
                    Divider()
                        .padding(.leading, 54)
                    Button {
                        HapticManager.shared.buttonTapped()
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                            setGroupShowsAll(group, !showsAll)
                        }
                    } label: {
                        Text(showsAll ? "Show fewer" : "Show \(hiddenCount) more")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Brand.action)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsAll ? "Show fewer \(group.title) accounts" : "Show \(hiddenCount) more \(group.title) accounts")
                }
            }
        }
        .background(DashboardCardBackground())
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func isGroupExpanded(_ group: BalanceAccountGroup) -> Bool {
        switch group {
        case .cash: return cashGroupExpanded
        case .investmentsAndBitcoin: return investmentsGroupExpanded
        case .debt: return debtGroupExpanded
        case .property: return propertyGroupExpanded
        }
    }

    private func setGroupExpanded(_ group: BalanceAccountGroup, _ expanded: Bool) {
        switch group {
        case .cash: cashGroupExpanded = expanded
        case .investmentsAndBitcoin: investmentsGroupExpanded = expanded
        case .debt: debtGroupExpanded = expanded
        case .property: propertyGroupExpanded = expanded
        }
    }

    private func groupShowsAll(_ group: BalanceAccountGroup) -> Bool {
        switch group {
        case .cash: return cashShowsAllAccounts
        case .investmentsAndBitcoin: return investmentsShowsAllAccounts
        case .debt, .property: return true
        }
    }

    private func setGroupShowsAll(_ group: BalanceAccountGroup, _ showsAll: Bool) {
        switch group {
        case .cash: cashShowsAllAccounts = showsAll
        case .investmentsAndBitcoin: investmentsShowsAllAccounts = showsAll
        case .debt, .property: break
        }
    }

    private func listGroupTotal(group: BalanceAccountGroup, accounts: [Account]) -> Decimal {
        BalanceAccountGrouping.total(
            for: group,
            accounts: accounts.map { account in
                BalanceAccountGrouping.Snapshot(
                    type: account.type,
                    currencyCode: account.currencyCode,
                    balance: usdLedgerBalance(for: account),
                    isHidden: account.isHiddenFlag,
                    scope: account.accountScope
                )
            }
        )
    }
    
    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if accountPagerTotalPages > 1 {
                pageDots(total: accountPagerTotalPages, selected: currentAccountPage)
                    .frame(maxWidth: .infinity)
            }
            accountChipPager(accounts: cashChipAccounts, page: $currentAccountPage)
        }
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
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Recent")
                            .font(.title3.weight(.semibold))
                        Spacer(minLength: 8)
                        Button("See all") {
                            showingAllTransactions = true
                        }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityHint("Shows all transactions for the selected scope")
                    }
                    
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
                                    comfortable: false,
                                    hidesAmounts: hideBalances,
                                    onReconcile: { entry in
                                        HapticManager.shared.buttonTapped()
                                        selectedRecentTransaction = entry
                                    }
                                ) {
                                    HapticManager.shared.buttonTapped()
                                    selectedRecentTransaction = entry
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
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
        if hideBalances {
            return "\(activityChipTitle), amounts hidden. Opens reports."
        }
        return "\(activityChipTitle). Opens reports."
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
        hideBalances
            ? BalancePrivacy.placeholder
            : periodSpendingTotal.formatted(.currency(code: "USD"))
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

    private var displayedCreditCardsSubtitle: String {
        if hideBalances {
            let count = inScopeCreditAccounts.count
            return count == 1 ? "1 Card" : "\(count) Cards"
        }
        return creditCardsSubtitle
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
    var alignment: Alignment = .leading

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(candidateSizes, id: \.self) { size in
                line(size: size)
                    .fixedSize(horizontal: true, vertical: false)
            }
            line(size: minSize)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: alignment)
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
    @AppStorage("hideBalances") private var hideBalances = false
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
        if hideBalances || prefersBitcoin {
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
        if hideBalances {
            return BalancePrivacy.placeholder
        }
        if prefersBitcoin {
            return bitcoinPrimaryText
        }
        return formatUSD(usdBalance)
    }

    private var accessibilityBalanceLabel: String {
        let name = account.name ?? "Account"
        if hideBalances {
            return "\(name), balance hidden"
        }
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

private struct BalanceAccountListRow: View {
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let account: Account
    let hideBalances: Bool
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

    private var displayedBalance: String {
        if hideBalances {
            return BalancePrivacy.placeholder
        }
        if prefersBitcoin {
            let btc = ledgerBalance
            let format = account.btcDisplayFormat ?? "sats"
            let body = MoneyFormatting.displayString(forBTC: abs(btc), displayFormat: format)
            let sign = btc < 0 ? "-" : ""
            if format == "sats" {
                return "\(sign)\(body) sats"
            }
            return "\(sign)₿\(body)"
        }
        return usdBalance.formatted(.currency(code: "USD"))
    }

    private var balanceColor: Color {
        if hideBalances {
            return .secondary
        }
        let amount = prefersBitcoin ? ledgerBalance : usdBalance
        return amount < 0 ? Color.red : .primary
    }

    private var subtitle: String {
        let typeTitle = BalanceAccountListRow.typeTitle(account.type)
        let scopeTitle = account.accountScope == "business" ? "Business" : "Personal"
        return "\(typeTitle) · \(scopeTitle)"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: Self.iconName(for: account.type))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Brand.navy, Color(red: 25 / 255, green: 91 / 255, blue: 166 / 255)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(account.name ?? "Account")
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        if account.isHiddenFlag {
                            Image(systemName: "eye.slash")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }

                Spacer(minLength: 8)

                Text(displayedBalance)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(balanceColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .privacySensitive()

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(account.isHiddenFlag ? 0.7 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityLabel: String {
        let name = account.name ?? "Account"
        if hideBalances {
            return "\(name), \(subtitle), balance hidden"
        }
        return "\(name), \(subtitle), \(displayedBalance)"
    }

    private static func typeTitle(_ type: String?) -> String {
        switch (type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "checking": return "Checking"
        case "savings": return "Savings"
        case "credit": return "Credit"
        case "cash": return "Cash"
        case "investment": return "Investment"
        case "digital wallet": return "Digital Wallet"
        case "real estate", "property": return "Real Estate"
        case "mortgage": return "Mortgage"
        case "installment loan", "loan": return "Installment Loan"
        default: return type?.capitalized ?? "Account"
        }
    }

    private static func iconName(for type: String?) -> String {
        switch (type ?? "").lowercased() {
        case "checking": return "building.columns"
        case "savings": return "banknote"
        case "credit": return "creditcard"
        case "cash": return "dollarsign.circle"
        case "investment": return "chart.line.uptrend.xyaxis"
        case "digital wallet": return "wallet.pass"
        case "real estate", "property": return "house"
        case "mortgage", "loan", "installment loan": return "building.2"
        default: return "building.columns"
        }
    }
}

private struct BalanceAllTransactionsView: View {
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var categoryManager: CategoryManager
    let scope: LedgerScope
    let includeHidden: Bool
    let onSelect: (LedgerEntry) -> Void
    @AppStorage("hideBalances") private var hideBalances = false
    @State private var entries: [LedgerEntry] = []

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if entries.isEmpty {
                    Text("No transactions in this scope.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                } else {
                    ForEach(Array(entries.enumerated()), id: \.element.objectID) { index, entry in
                        if let account = entry.account {
                            if index > 0 {
                                Divider()
                                    .padding(.horizontal, 16)
                            }
                            TransactionRow(
                                entry: entry,
                                account: account,
                                showsRunningBalance: false,
                                showsAccountInSubtitle: true,
                                showsReconcileControl: false,
                                comfortable: false,
                                hidesAmounts: hideBalances,
                                onReconcile: { _ in onSelect(entry) }
                            ) {
                                onSelect(entry)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(DashboardBackground())
        .navigationTitle("Transactions")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onChange(of: accountViewModel.ledgerRevision) { _, _ in
            reload()
        }
    }

    private func reload() {
        entries = accountViewModel.recentTransactions(
            limit: 10_000,
            daysBack: nil,
            scope: scope,
            includeHidden: includeHidden
        ).filter { $0.account != nil }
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
