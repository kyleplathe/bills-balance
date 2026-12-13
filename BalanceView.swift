import SwiftUI
import Charts
import UIKit

// Cash register style balance text with digit rotation
private struct CashRegisterBalanceText: View {
    let value: String
    let previousValue: String?
    let fontSize: CGFloat
    @State private var displayedValue: String
    @State private var digitRotations: [Double]
    
    init(value: String, previousValue: String?, fontSize: CGFloat) {
        self.value = value
        self.previousValue = previousValue
        self.fontSize = fontSize
        _displayedValue = State(initialValue: previousValue ?? value)
        _digitRotations = State(initialValue: Array(repeating: 0, count: value.count))
    }
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(displayedValue.enumerated()), id: \.offset) { index, char in
                Text(String(char))
                    .font(.system(size: fontSize, weight: .bold, design: .rounded))
                    .rotation3DEffect(
                        .degrees(digitRotations[safe: index] ?? 0),
                        axis: (x: 1, y: 0, z: 0),
                        perspective: 0.3
                    )
            }
        }
        .onChange(of: value) { oldValue, newValue in
            if oldValue != newValue {
                // Animate each digit that changed
                for (index, newChar) in newValue.enumerated() {
                    let oldChar = oldValue.count > index ? oldValue[oldValue.index(oldValue.startIndex, offsetBy: index)] : nil
                    if oldChar != newChar {
                        // Animate this digit
                        withAnimation(.easeOut(duration: 0.25).delay(Double(index) * 0.03)) {
                            digitRotations[index] = 180
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.125 + Double(index) * 0.03) {
                            if displayedValue.count > index {
                                let startIndex = displayedValue.startIndex
                                let charIndex = displayedValue.index(startIndex, offsetBy: index)
                                displayedValue.replaceSubrange(charIndex...charIndex, with: String(newChar))
                            }
                            withAnimation(.easeIn(duration: 0.25)) {
                                digitRotations[index] = 360
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                digitRotations[index] = 0
                            }
                        }
                    }
                }
                // Update displayed value for length changes
                if newValue.count != displayedValue.count {
                    displayedValue = newValue
                    digitRotations = Array(repeating: 0, count: newValue.count)
                }
            }
        }
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? {
        return indices.contains(index) ? self[index] : nil
    }
}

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
        return title + 2 + amount + 2 + subtitle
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
    @State private var showingTransfer = false
    @State private var currentAccountPage = 0
    @State private var balanceChipPage = 0
    @State private var showingCreditCardList = false
    @State private var activityChartAppeared = false
    @State private var selectedRecentTransaction: LedgerEntry?
    
    var body: some View {
        NavigationStack {
            navigationContent
        }
    }
    
    private var navigationContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if accountViewModel.accounts.isEmpty {
                    emptyStateView
                } else {
                    VStack(spacing: 8) {
                        summaryChipCards
                        if !visibleAccounts.isEmpty {
                            accountsSection
                        }
                    }
                    recentTransactionsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .refreshable {
            await CloudSyncService.shared.syncFromUser(
                context: PersistenceController.shared.container.viewContext
            )
        }
        .navigationTitle("Balance")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                addButton
                transferButton
                menuButton
            }
        }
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
        .onAppear {
            accountViewModel.fetchAccounts()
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
    
    private var summaryChipCards: some View {
        VStack(alignment: .leading, spacing: 12) {
            LedgerScopeChip(scope: scopeBinding)
            summaryGrid
        }
    }

    private var scopeBinding: Binding<LedgerScope> {
        Binding(
            get: { reportsViewModel.ledgerScope },
            set: { reportsViewModel.setLedgerScope($0) }
        )
    }

    private var summaryGrid: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow(alignment: .top) {
                VStack(alignment: .leading, spacing: 16) {
                    currentBalanceChip
                    if !visibleAccounts.isEmpty {
                        Text("Accounts")
                            .font(.title3.weight(.semibold))
                    }
                }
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
        ChipCard(verticalPadding: 10, horizontalPadding: 12) {
            if inScopeCreditAccounts.isEmpty {
                currentBalancePage
            } else {
                TabView(selection: $balanceChipPage) {
                    currentBalancePage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .tag(0)
                    creditCardsPage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { openCreditCards() })
                        .tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: BalanceChipMetrics.pageHeight)
            }
        }
        .overlay(alignment: .bottom) {
            if !inScopeCreditAccounts.isEmpty {
                balanceChipPageDots
            }
        }
        .onChange(of: inScopeCreditAccounts.count) { _, count in
            if count == 0 {
                balanceChipPage = 0
            }
        }
    }

    private var currentBalancePage: some View {
        VStack(alignment: .leading, spacing: 2) {
            FittedChipLine(
                text: "Current Balance",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .secondary
            )

            Button {
                toggleBalancePrivacy()
            } label: {
                FittedChipLine(
                    text: displayedTotalBalance,
                    maxSize: 26,
                    minSize: 13,
                    weight: .bold,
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
                color: .secondary
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(currentBalanceAccessibilityLabel)
        .accessibilityHint("Shows or hides current balance")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleBalancePrivacy() }
    }

    private var creditCardsPage: some View {
        VStack(alignment: .leading, spacing: 2) {
            FittedChipLine(
                text: "Credit Cards",
                maxSize: 13,
                minSize: 10,
                weight: .medium,
                color: .secondary
            )

            FittedChipLine(
                text: displayedCreditOwed,
                maxSize: 26,
                minSize: 13,
                weight: .bold,
                design: .rounded
            )
            .contentTransition(.opacity)
            .privacySensitive()

            FittedChipLine(
                text: creditCardsSubtitle,
                maxSize: 13,
                minSize: 10,
                weight: .regular,
                color: .secondary
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(creditCardsAccessibilityLabel)
        .accessibilityHint(inScopeCreditAccounts.count == 1 ? "Opens credit card" : "Opens credit cards")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openCreditCards() }
    }

    private var balanceChipPageDots: some View {
        HStack(spacing: 5) {
            ForEach(0..<2, id: \.self) { index in
                Circle()
                    .fill(index == balanceChipPage ? Color.primary : Color.secondary.opacity(0.3))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.bottom, 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var periodActivityChip: some View {
        Button {
            showingReports = true
        } label: {
            ChipCard(verticalPadding: 10, horizontalPadding: 12) {
                VStack(alignment: .leading, spacing: 2) {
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
                        date: reportsViewModel.presentPeriodAnchor()
                    )
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activityAccessibilityLabel)
    }
    
    // MARK: - Accounts Section
    
    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if visibleAccounts.isEmpty {
                Text("No accounts to display")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 20)
            } else {
                // Calculate number of pages (4 accounts per page)
                let accountsPerPage = 4
                let totalPages = (visibleAccounts.count + accountsPerPage - 1) / accountsPerPage
                
                VStack(spacing: 8) {
                    TabView(selection: $currentAccountPage) {
                        ForEach(0..<totalPages, id: \.self) { pageIndex in
                            let startIndex = pageIndex * accountsPerPage
                            let endIndex = min(startIndex + accountsPerPage, visibleAccounts.count)
                            let pageAccounts = Array(visibleAccounts[startIndex..<endIndex])
                            
                            LazyVGrid(columns: [
                                GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)
                            ], alignment: .leading, spacing: 12) {
                                // Fill with actual accounts first
                                ForEach(pageAccounts, id: \.objectID) { account in
                                    AccountChipCard(account: account) {
                                        selectedAccount = account
                                        showingAccountDetail = true
                                    }
                                }
                                // Fill remaining slots with invisible spacers to maintain grid order
                                ForEach(pageAccounts.count..<accountsPerPage, id: \.self) { _ in
                                    Color.clear
                                        .frame(height: AccountChipLayout.height)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .tag(pageIndex)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .frame(height: AccountChipLayout.pageHeight)
                    
                    // Custom page indicator below the chips
                    if totalPages > 1 {
                        HStack(spacing: 8) {
                            ForEach(0..<totalPages, id: \.self) { index in
                                Circle()
                                    .fill(index == currentAccountPage ? Color.primary : Color.secondary.opacity(0.3))
                                    .frame(width: 8, height: 8)
                            }
                        }
                    }
                }
            }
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
        let transactions = recentTransactions.prefix(5)
        return Group {
            if !transactions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent")
                        .font(.title3.weight(.semibold))
                    
                    VStack(spacing: 0) {
                        ForEach(Array(transactions), id: \.objectID) { entry in
                            if let account = entry.account {
                                TransactionRow(
                                    entry: entry,
                                    account: account,
                                    showsRunningBalance: false,
                                    showsAccountInSubtitle: true,
                                    showsReconcileControl: false,
                                    onReconcile: { entry in
                                        HapticManager.shared.buttonTapped()
                                        selectedRecentTransaction = entry
                                    }
                                ) {
                                    HapticManager.shared.buttonTapped()
                                    selectedRecentTransaction = entry
                                }
                                .padding(.vertical, 6)
                            }
                        }
                    }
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
        reportsViewModel.periodSpendingTotal(for: activityPeriod)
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
                && !ActivityLedgerRules.isCreditAccount(account.type)
        }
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

    private var combinedCreditLimit: Decimal {
        inScopeCreditAccounts.reduce(Decimal.zero) { partial, account in
            partial + (account.creditLimitDecimal ?? 0)
        }
    }

    private var creditCardsSubtitle: String {
        CreditCardTotals.subtitle(
            owed: creditOwedTotal,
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
            return "Credit cards, \(amount) owed, \(creditCardsSubtitle) limit"
        }
        let count = inScopeCreditAccounts.count
        let noun = count == 1 ? "card" : "cards"
        return "Credit cards, \(amount) owed, \(count) \(noun)"
    }
    
    private var activityPeriod: ReportsViewModel.WalletPeriod {
        reportsViewModel.lastUsedWalletPeriod
    }
    
    private var recentTransactions: [LedgerEntry] {
        accountViewModel.recentTransactions(limit: 20, daysBack: 30)
            .filter { entry in
                guard let account = entry.account else { return false }
                guard reportsViewModel.ledgerScope.matches(account.accountScope) else { return false }
                return showInactiveAccounts || !account.isHiddenFlag
            }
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
    @Environment(\.colorScheme) private var colorScheme
    var verticalPadding: CGFloat = 16
    var horizontalPadding: CGFloat = 16
    var fillHeight: Bool = false
    @ViewBuilder let content: Content
    
    var body: some View {
        // Match bills page styling exactly
        let backgroundColor: Color = colorScheme == .dark 
            ? Color.black.opacity(0.82) 
            : Color(.secondarySystemBackground)
        let borderColor: Color = colorScheme == .dark 
            ? Color.white.opacity(0.08) 
            : Color.black.opacity(0.06)
        
        content
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(backgroundColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(borderColor)
                        )
            )
    }
}

// MARK: - Account Chip Card

private enum AccountChipLayout {
    static let height: CGFloat = 72
    static let spacing: CGFloat = 12
    static var pageHeight: CGFloat { height * 2 + spacing }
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
            VStack(alignment: .leading, spacing: 2) {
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
                        weight: .regular,
                        color: .white.opacity(0.9)
                    )
                    if account.isHiddenFlag {
                        Image(systemName: "eye.slash")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.8))
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(accountGradient)
            )
        }
        .buttonStyle(.plain)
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
        let baseBlue = Color.blue
        let darkerBlue = Color(red: 0.0, green: 0.4, blue: 0.8)
        let hash = abs((account.name ?? "").hashValue)
        let variation = Double(hash % 20) / 100.0

        return LinearGradient(
            gradient: Gradient(colors: [
                baseBlue.opacity(1.0 - variation),
                darkerBlue.opacity(0.9 + variation)
            ]),
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func formatUSD(_ balance: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.currencySymbol = "$"
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        return formatter.string(from: balance as NSDecimalNumber) ?? "$\(balance)"
    }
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

