import Foundation
import CoreData

enum SampleDataSeeder {
    static let sampleNotes = "Sample data"

    @MainActor
    static func seedIfNeeded(
        accountViewModel: AccountViewModel,
        billViewModel: BillViewModel,
        paycheckViewModel: PaycheckViewModel
    ) {
        guard OnboardingManager.shared.shouldLoadSampleData else { return }
        OnboardingManager.shared.shouldLoadSampleData = false
        seed(
            accountViewModel: accountViewModel,
            billViewModel: billViewModel,
            paycheckViewModel: paycheckViewModel
        )
    }

    @MainActor
    static func seed(
        accountViewModel: AccountViewModel,
        billViewModel: BillViewModel,
        paycheckViewModel: PaycheckViewModel
    ) {
        accountViewModel.fetchAccounts()
        if !accountViewModel.accounts.isEmpty { return }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let year = calendar.component(.year, from: today)

        // Add last so Everyday Checking stays at the top of Cash.
        let mortgage = makeAccount(accountViewModel, name: "Home Loan", type: "mortgage", balance: -248_600, scope: "personal")
        let home = makeAccount(accountViewModel, name: "Home", type: "real estate", balance: 277_100, scope: "personal")
        let travelCard = makeAccount(accountViewModel, name: "Travel Card", type: "credit", balance: -412.18, scope: "personal", creditLimit: 6_000)
        let studioCard = makeAccount(accountViewModel, name: "Studio Card", type: "credit", balance: -286.40, scope: "business", creditLimit: 4_500)
        let everydayCard = makeAccount(accountViewModel, name: "Everyday Card", type: "credit", balance: -918.40, scope: "personal", creditLimit: 8_000)
        let affirm = makeAccount(accountViewModel, name: "Affirm", type: "installment loan", balance: -640, scope: "personal")
        let cherry = makeAccount(accountViewModel, name: "Cherry", type: "installment loan", balance: -318.25, scope: "personal")
        let bitcoin = makeAccount(
            accountViewModel,
            name: "Cold Storage",
            type: "digital wallet",
            balance: Decimal(string: "0.0842")!,
            scope: "personal",
            currency: "BTC",
            startingBalanceUSD: 7_420,
            startingBalanceBTCPrice: 88_120
        )
        let brokerage = makeAccount(accountViewModel, name: "Brokerage", type: "investment", balance: 6_840.12, scope: "personal")
        let roth = makeAccount(accountViewModel, name: "Roth IRA", type: "investment", balance: 4_215.50, scope: "personal")
        let workplace = makeAccount(accountViewModel, name: "Workplace Plan", type: "investment", balance: 3_180.00, scope: "personal")
        let hsa = makeAccount(accountViewModel, name: "HSA", type: "investment", balance: 1_126.40, scope: "personal")
        let walletCash = makeAccount(accountViewModel, name: "Wallet Cash", type: "digital wallet", balance: 86.20, scope: "personal")
        let cash = makeAccount(accountViewModel, name: "Cash", type: "cash", balance: 140, scope: "personal")
        let studioSavings = makeAccount(accountViewModel, name: "Studio Savings", type: "savings", balance: 410.55, scope: "business")
        let studioChecking = makeAccount(accountViewModel, name: "Studio Checking", type: "checking", balance: 518.40, scope: "business")
        let savings = makeAccount(accountViewModel, name: "Savings", type: "savings", balance: 1_086.75, scope: "personal")
        let checking = makeAccount(accountViewModel, name: "Everyday Checking", type: "checking", balance: 3_642.18, scope: "personal")

        _ = (mortgage, home, travelCard, studioCard, everydayCard, affirm, cherry, bitcoin, brokerage, roth, workplace, hsa, walletCash, cash, studioSavings)

        paycheckViewModel.addPaycheck(
            name: "Paycheck",
            amount: 2_180,
            firstDepositDate: date(calendar, year: year, month: 1, day: 2),
            recurrenceType: "weekly",
            recurrenceInterval: 2,
            autoReconcile: false,
            notes: sampleNotes,
            account: checking
        )
        paycheckViewModel.addPaycheck(
            name: "Studio Draw",
            amount: 850,
            firstDepositDate: date(calendar, year: year, month: 1, day: 15),
            recurrenceType: "monthly",
            recurrenceInterval: 1,
            autoReconcile: false,
            notes: sampleNotes,
            account: studioChecking
        )

        seedYearActivity(
            accountViewModel: accountViewModel,
            calendar: calendar,
            year: year,
            today: today,
            checking: checking,
            savings: savings,
            studioChecking: studioChecking,
            everydayCard: everydayCard
        )

        let decemberBills: [SampleBill] = [
            .init(name: "Rent", amount: 1_650, day: 1, account: checking, category: "Housing", autoPay: true),
            .init(name: "Internet", amount: 64, day: 1, account: checking, category: "Utilities", autoPay: true),
            .init(name: "Health Plan", amount: Decimal(string: "78.40")!, day: 1, account: savings, category: "Healthcare", autoPay: true),
            .init(name: "Health Plan", amount: Decimal(string: "126.50")!, day: 1, account: savings, category: "Healthcare", autoPay: true),
            .init(name: "Dental Plan", amount: 38, day: 1, account: savings, category: "Healthcare", autoPay: true),
            .init(name: "Condo Fee", amount: 210, day: 1, account: checking, category: "Housing", autoPay: true),
            .init(name: "Mortgage", amount: 1_186, day: 3, account: checking, category: "Housing", autoPay: true, trackInBitcoin: true),
            .init(name: "HOA Dues", amount: 78, day: 3, account: checking, category: "Housing", autoPay: true, trackInBitcoin: true),
            .init(name: "Pet Supplies", amount: Decimal(string: "46.80")!, day: 5, account: savings, category: "Shopping", recurrence: "weekly", interval: 5),
            .init(name: "Music Plan", amount: Decimal(string: "9.99")!, day: 8, account: checking, category: "Subscriptions", autoPay: true),
            .init(name: "Phone", amount: 48, day: 12, account: checking, category: "Utilities", autoPay: true),
            .init(name: "Electric", amount: Decimal(string: "112.40")!, day: 18, account: checking, category: "Utilities"),
            .init(name: "Studio Phone", amount: 24, day: 25, account: studioChecking, category: "Utilities", autoPay: false)
        ]

        for bill in decemberBills {
            addBill(
                billViewModel,
                bill,
                due: date(calendar, year: year, month: 12, day: bill.day),
                paid: true
            )
        }

        let pendingStudio: [(String, Decimal, String)] = [
            ("Social Ads", 42, "Advertising"),
            ("Design", 18, "Contract Labor"),
            ("Booking", 29, "Travel")
        ]
        let pendingDate = date(calendar, year: year, month: 12, day: 25)
        for (title, amount, category) in pendingStudio {
            accountViewModel.addManualEntry(
                to: studioChecking,
                title: title,
                btcAmount: nil,
                usdAmount: -amount,
                btcPriceAtTransaction: nil,
                date: pendingDate,
                notes: sampleNotes,
                isReconciled: false,
                category: category,
                kind: LedgerKind.spend
            )
        }

        reconcilePaidBillEntries(accountViewModel)

        accountViewModel.fetchAccounts()
        billViewModel.fetchBills()
        paycheckViewModel.fetchPaychecks()
    }

    @MainActor
    private static func makeAccount(
        _ viewModel: AccountViewModel,
        name: String,
        type: String,
        balance: Decimal,
        scope: String,
        currency: String = "USD",
        creditLimit: Decimal? = nil,
        startingBalanceUSD: Decimal? = nil,
        startingBalanceBTCPrice: Decimal? = nil
    ) -> Account {
        let account = viewModel.addAccount(
            name: name,
            type: type,
            startingBalance: balance,
            currency: currency,
            startingBalanceUSD: startingBalanceUSD,
            startingBalanceBTCPrice: startingBalanceBTCPrice
        )
        account.accountScope = scope
        if let creditLimit {
            account.creditLimitDecimal = creditLimit
        }
        return account
    }

    @MainActor
    private static func addBill(
        _ viewModel: BillViewModel,
        _ bill: SampleBill,
        due: Date,
        paid: Bool
    ) {
        guard let created = viewModel.addBill(
            name: bill.name,
            amount: bill.amount,
            dueDate: due,
            notes: sampleNotes,
            recurrenceType: bill.recurrence,
            recurrenceInterval: bill.interval,
            autoPay: bill.autoPay,
            account: bill.account,
            category: bill.category,
            trackInBitcoin: bill.trackInBitcoin,
            skipDuplicateCheck: true
        ) else { return }
        if paid {
            viewModel.togglePaidStatus(for: created)
        }
    }

    @MainActor
    private static func seedYearActivity(
        accountViewModel: AccountViewModel,
        calendar: Calendar,
        year: Int,
        today: Date,
        checking: Account,
        savings: Account,
        studioChecking: Account,
        everydayCard: Account
    ) {
        let monthlySpend: [(String, Decimal, Int, String, Account)] = [
            ("Neighborhood Market", 86.42, 6, "Groceries", checking),
            ("City Transit", 28, 8, "Transportation", checking),
            ("Corner Cafe", 16.75, 11, "Food & Dining", checking),
            ("Hardware Store", 42.18, 14, "Shopping", checking),
            ("Pharmacy", 19.60, 17, "Healthcare", checking),
            ("Farmers Market", 31.25, 21, "Groceries", checking),
            ("Fuel", 48.10, 24, "Transportation", everydayCard)
        ]
        let monthScale: [Decimal] = [
            0.72, 0.78, 0.70, 0.84, 0.90, 0.96,
            1.28, 1.10, 1.04, 1.22, 1.64, 1.08
        ]

        for month in 1...12 {
            let payday = date(calendar, year: year, month: month, day: 2)
            if payday <= today {
                accountViewModel.addManualEntry(
                    to: checking,
                    title: "Paycheck",
                    btcAmount: nil,
                    usdAmount: 2_180,
                    btcPriceAtTransaction: nil,
                    date: payday,
                    notes: sampleNotes,
                    isReconciled: true,
                    category: "Income",
                    kind: LedgerKind.income
                )
            }

            let studioPayday = date(calendar, year: year, month: month, day: 15)
            if studioPayday <= today {
                accountViewModel.addManualEntry(
                    to: studioChecking,
                    title: "Studio Draw",
                    btcAmount: nil,
                    usdAmount: 850,
                    btcPriceAtTransaction: nil,
                    date: studioPayday,
                    notes: sampleNotes,
                    isReconciled: true,
                    category: "Income",
                    kind: LedgerKind.income
                )
            }

            let scale = monthScale[month - 1]
            for (title, amount, day, category, account) in monthlySpend {
                let spendDate = date(calendar, year: year, month: month, day: day)
                guard spendDate <= today else { continue }
                let scaled = (amount * scale).rounded(2)
                accountViewModel.addManualEntry(
                    to: account,
                    title: title,
                    btcAmount: nil,
                    usdAmount: -scaled,
                    btcPriceAtTransaction: nil,
                    date: spendDate,
                    notes: sampleNotes,
                    isReconciled: spendDate < calendar.date(byAdding: .day, value: -2, to: today) ?? today,
                    category: category,
                    kind: LedgerKind.spend
                )
            }
        }

        accountViewModel.addManualEntry(
            to: checking,
            title: "Transfer to Savings",
            btcAmount: nil,
            usdAmount: -250,
            btcPriceAtTransaction: nil,
            date: calendar.date(byAdding: .day, value: -6, to: today) ?? today,
            notes: sampleNotes,
            isReconciled: true,
            category: "Transfer",
            kind: LedgerKind.transfer
        )
        accountViewModel.addManualEntry(
            to: savings,
            title: "Transfer from Checking",
            btcAmount: nil,
            usdAmount: 250,
            btcPriceAtTransaction: nil,
            date: calendar.date(byAdding: .day, value: -6, to: today) ?? today,
            notes: sampleNotes,
            isReconciled: true,
            category: "Transfer",
            kind: LedgerKind.transfer
        )
    }

    @MainActor
    private static func reconcilePaidBillEntries(_ accountViewModel: AccountViewModel) {
        accountViewModel.fetchAccounts()
        for account in accountViewModel.accounts {
            let entries = account.ledgerEntries as? Set<LedgerEntry> ?? []
            for entry in entries where entry.bill != nil && !entry.isReconciledFlag {
                accountViewModel.toggleReconciled(for: entry)
            }
        }
    }

    private static func date(_ calendar: Calendar, year: Int, month: Int, day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: min(day, 28))) ?? Date()
    }

    private struct SampleBill {
        var name: String
        var amount: Decimal
        var day: Int
        var account: Account
        var category: String
        var autoPay: Bool = false
        var recurrence: String = "monthly"
        var interval: Int = 1
        var trackInBitcoin: Bool = false
    }
}

private extension Decimal {
    func rounded(_ scale: Int) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }
}
