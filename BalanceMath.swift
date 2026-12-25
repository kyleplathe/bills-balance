import Foundation

/// Checkbook and projected-available math, kept pure for unit tests.
enum BalanceMath {
    /// Starting balance plus signed amounts of reconciled (cleared) entries.
    static func cleared(startingBalance: Decimal, reconciledSignedAmounts: [Decimal]) -> Decimal {
        reconciledSignedAmounts.reduce(startingBalance, +)
    }

    /// Current ledger total minus unpaid bills in the window, plus expected income in the window.
    static func available(currentBalance: Decimal, pendingBills: Decimal, pendingIncome: Decimal) -> Decimal {
        currentBalance - (pendingBills - pendingIncome)
    }

    /// Account spendable: ledger total minus pending inflows that have not cleared yet.
    /// Pending outflows still count so reserved spending is not treated as available.
    static func spendable(currentBalance: Decimal, pendingIncome: Decimal) -> Decimal {
        currentBalance - pendingIncome
    }

    static func windowEnd(from start: Date, days: Int, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: max(days, 1), to: calendar.startOfDay(for: start)) ?? start
    }

    static func isInProjectionWindow(_ date: Date, start: Date, days: Int, calendar: Calendar = .current) -> Bool {
        let windowStart = calendar.startOfDay(for: start)
        let windowEnd = windowEnd(from: start, days: days, calendar: calendar)
        let day = calendar.startOfDay(for: date)
        return day >= windowStart && day < windowEnd
    }

    /// Headline cash total: hidden accounts never contribute, even when shown in the list.
    static func totalVisible(amounts: [(amount: Decimal, isHidden: Bool)]) -> Decimal {
        amounts.reduce(.zero) { partial, item in
            item.isHidden ? partial : partial + item.amount
        }
    }

    /// Amount owed on a liability. Credit-style books store owed as a negative balance.
    /// A positive stored balance is also treated as owed so a loan entered as 250000 still reduces net worth.
    static func liabilityOwed(balance: Decimal) -> Decimal {
        balance < 0 ? -balance : balance
    }

    /// Net worth = cash + investments + real estate − credit cards owed − mortgage owed.
    /// Pass owed amounts as positive numbers.
    static func netWorth(
        cash: Decimal,
        investments: Decimal,
        realEstate: Decimal,
        creditCardsOwed: Decimal,
        mortgageBalance: Decimal
    ) -> Decimal {
        cash + investments + realEstate - creditCardsOwed - mortgageBalance
    }

    struct NetWorthAccount: Equatable {
        var type: String?
        var balance: Decimal
        var isHidden: Bool
    }

    /// Classifies visible accounts into the net-worth buckets. Hidden rows never contribute.
    static func netWorth(accounts: [NetWorthAccount]) -> Decimal {
        var cash: Decimal = 0
        var investments: Decimal = 0
        var realEstate: Decimal = 0
        var creditCardsOwed: Decimal = 0
        var mortgageBalance: Decimal = 0

        for account in accounts where !account.isHidden {
            if ActivityLedgerRules.isCreditAccount(account.type) {
                creditCardsOwed += CreditCardTotals.owed(balance: account.balance)
            } else if AccountClassification.isLongTermLiability(account.type) {
                mortgageBalance += liabilityOwed(balance: account.balance)
            } else if AccountClassification.isLongTermAsset(account.type) {
                realEstate += account.balance
            } else if AccountClassification.isInvestment(account.type) {
                investments += account.balance
            } else {
                cash += account.balance
            }
        }

        return netWorth(
            cash: cash,
            investments: investments,
            realEstate: realEstate,
            creditCardsOwed: creditCardsOwed,
            mortgageBalance: mortgageBalance
        )
    }
}
