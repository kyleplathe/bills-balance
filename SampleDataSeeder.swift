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

        let checking = accountViewModel.addAccount(
            name: "Household Checking",
            type: "checking",
            startingBalance: 4200
        )
        let savings = accountViewModel.addAccount(
            name: "Savings",
            type: "savings",
            startingBalance: 1800
        )

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        paycheckViewModel.addPaycheck(
            name: "Paycheck",
            amount: 2400,
            firstDepositDate: calendar.date(byAdding: .day, value: -12, to: today) ?? today,
            recurrenceType: "weekly",
            recurrenceInterval: 2,
            autoReconcile: true,
            notes: sampleNotes,
            account: checking
        )

        let sampleBills: [(String, Decimal, Int, String, Bool)] = [
            ("Internet", 79.99, -8, "Utilities", true),
            ("Phone", 45, -4, "Utilities", true),
            ("Netflix", 15.99, 2, "Subscriptions", false),
            ("Electric", 120.50, 5, "Utilities", false),
            ("Rent", 1500, 9, "Housing", false)
        ]

        for (name, amount, dayOffset, category, paid) in sampleBills {
            let due = calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
            if let bill = billViewModel.addBill(
                name: name,
                amount: amount,
                dueDate: due,
                notes: sampleNotes,
                recurrenceType: "monthly",
                recurrenceInterval: 1,
                account: checking,
                category: category,
                skipDuplicateCheck: true
            ), paid {
                billViewModel.togglePaidStatus(for: bill)
            }
        }

        let spends: [(String, Decimal, Int, String)] = [
            ("Payday deposit", 2400, -12, "Income"),
            ("Neighborhood Market", -86.42, -11, "Groceries"),
            ("City Transit", -28.00, -9, "Transportation"),
            ("Corner Cafe", -14.75, -7, "Food & Dining"),
            ("Hardware Store", -42.18, -5, "Shopping"),
            ("Pharmacy", -19.60, -3, "Healthcare"),
            ("Farmers Market", -31.25, -1, "Groceries"),
            ("Transfer to Savings", -250, -6, "Transfer")
        ]

        for (title, amount, dayOffset, category) in spends {
            let date = calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
            let kind: String
            if category == "Income" {
                kind = LedgerKind.income
            } else if category == "Transfer" {
                kind = LedgerKind.transfer
            } else {
                kind = LedgerKind.spend
            }
            accountViewModel.addManualEntry(
                to: checking,
                title: title,
                btcAmount: nil,
                usdAmount: amount,
                btcPriceAtTransaction: nil,
                date: date,
                notes: sampleNotes,
                isReconciled: dayOffset < -2,
                category: category,
                kind: kind
            )
        }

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

        accountViewModel.fetchAccounts()
        billViewModel.fetchBills()
        paycheckViewModel.fetchPaychecks()
    }
}
