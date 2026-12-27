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

/// Balance list groups. Every account belongs to exactly one group.
enum BalanceAccountGroup: String, CaseIterable, Identifiable {
    case cash
    case investmentsAndBitcoin
    case debt
    case property

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cash: return "Cash"
        case .investmentsAndBitcoin: return "Investments & Bitcoin"
        case .debt: return "Debt"
        case .property: return "Property"
        }
    }

    var startsExpanded: Bool {
        switch self {
        case .cash, .investmentsAndBitcoin: return true
        case .debt, .property: return false
        }
    }

    var storageKey: String {
        "balanceGroup.\(rawValue).expanded"
    }

    /// Cash and Investments preview the first four rows until the user expands the rest.
    var previewLimit: Int? {
        switch self {
        case .cash, .investmentsAndBitcoin: return 4
        case .debt, .property: return nil
        }
    }
}

/// Pure grouping and totals for the Balance list. Hidden accounts never contribute to totals.
enum BalanceAccountGrouping {
    struct Snapshot: Equatable {
        var type: String?
        var currencyCode: String
        var balance: Decimal
        var isHidden: Bool
        var scope: String?
    }

    static func group(type: String?, currencyCode: String) -> BalanceAccountGroup {
        if ActivityLedgerRules.isCreditAccount(type) {
            return .debt
        }
        let normalized = AccountClassification.normalizedType(type)
        if normalized == "loan" || normalized == "installment loan" {
            return .debt
        }
        if AccountClassification.isLongTermAsset(type) || normalized == "mortgage" {
            return .property
        }
        if AccountClassification.isInvestment(type) || currencyCode.uppercased() == "BTC" {
            return .investmentsAndBitcoin
        }
        return .cash
    }

    static func matchesScope(_ snapshot: Snapshot, scope: LedgerScope) -> Bool {
        scope.matches(snapshot.scope)
    }

    static func visibleSnapshots(
        _ snapshots: [Snapshot],
        scope: LedgerScope,
        includeHidden: Bool
    ) -> [Snapshot] {
        snapshots.filter { snapshot in
            (includeHidden || !snapshot.isHidden) && matchesScope(snapshot, scope: scope)
        }
    }

    static func grouped(_ snapshots: [Snapshot]) -> [(group: BalanceAccountGroup, accounts: [Snapshot])] {
        var buckets: [BalanceAccountGroup: [Snapshot]] = [:]
        for snapshot in snapshots {
            let group = group(type: snapshot.type, currencyCode: snapshot.currencyCode)
            buckets[group, default: []].append(snapshot)
        }
        return BalanceAccountGroup.allCases.compactMap { group in
            guard let accounts = buckets[group], !accounts.isEmpty else { return nil }
            return (group, accounts)
        }
    }

    static func total(for group: BalanceAccountGroup, accounts: [Snapshot]) -> Decimal {
        let visible = accounts.filter { !$0.isHidden }
        switch group {
        case .cash, .investmentsAndBitcoin:
            return visible.reduce(.zero) { $0 + $1.balance }
        case .debt:
            let owed = visible.reduce(Decimal.zero) { partial, account in
                if ActivityLedgerRules.isCreditAccount(account.type) {
                    return partial + CreditCardTotals.owed(balance: account.balance)
                }
                return partial + BalanceMath.liabilityOwed(balance: account.balance)
            }
            return -owed
        case .property:
            return BalanceMath.netWorth(accounts: visible.map {
                BalanceMath.NetWorthAccount(type: $0.type, balance: $0.balance, isHidden: $0.isHidden)
            })
        }
    }
}
