import Foundation

enum LedgerScope: String, CaseIterable, Identifiable {
    case all
    case personal
    case business

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .personal: return "Personal"
        case .business: return "Business"
        }
    }

    func matches(_ scope: String?) -> Bool {
        switch self {
        case .all: return true
        case .personal: return (scope ?? "personal") != "business"
        case .business: return scope == "business"
        }
    }
}

enum ScheduleC {
    static let categories: [String] = [
        "COGS / Parts",
        "Advertising & Marketing",
        "Software & Subscriptions",
        "Tools & Equipment",
        "Office Supplies",
        "Travel & Lodging",
        "Meals (50%)",
        "Car & Truck",
        "Education & Training",
        "Contract Labor",
        "Bank & Merchant Fees",
        "Insurance",
        "Professional Services",
        "Utilities / Home Office",
        "Other Business"
    ]

    static func deductible(category: String?, gross: Decimal) -> Decimal {
        guard category == "Meals (50%)" else { return gross }
        return gross * Decimal(string: "0.5")!
    }
}

/// Spending contribution shared by Activity and the tax report.
/// Postgres `private.spending_contribution` is the server copy of the same rule.
enum LedgerKind {
    static let spend = "spend"
    static let income = "income"
    static let transfer = "transfer"
    static let cardPayment = "card_payment"
    static let fee = "fee"
    static let refund = "refund"
    static let adjustment = "adjustment"

    static func spendingContribution(kind: String, amount: Decimal, fee: Decimal = 0) -> Decimal {
        let base = abs(amount)
        switch kind {
        case refund: return -base
        case spend: return base + abs(fee)
        case Self.fee: return base
        default: return 0
        }
    }

    static func countsAsSpending(_ kind: String) -> Bool {
        kind == spend || kind == fee || kind == refund
    }

    static func cardNetLabel(spent: Decimal, paid: Decimal) -> String {
        let spentText = money(spent)
        let paidText = money(paid)
        if spent >= paid {
            return "Spent \(spentText) vs. Paid \(paidText) → +\(money(spent - paid)) added"
        }
        return "Spent \(spentText) vs. Paid \(paidText) → -\(money(paid - spent)) paid down"
    }

    static func money(_ amount: Decimal) -> String {
        let number = NSDecimalNumber(decimal: amount)
        let sign = number.doubleValue < 0 ? "-" : ""
        let value = Swift.abs(number.doubleValue)
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        return "\(sign)$\(formatted)"
    }

    /// Title and marker checks are import suggestions. Stored `kind` is what totals use.
    static func suggestedKind(
        accountType: String?,
        isCredit: Bool,
        title: String,
        category: String?,
        notes: String?,
        cardNames: [String]
    ) -> String {
        if LedgerTransfer.pairId(from: notes) != nil
            || LedgerTransfer.isTransfer(category: category, title: title) {
            return ActivityLedgerRules.isCreditAccount(accountType) && isCredit && title.lowercased().contains("payment")
                ? cardPayment
                : transfer
        }
        let blob = "\(title) \(category ?? "")".lowercased()
        if blob.contains("refund") { return refund }
        if ActivityLedgerRules.isCardPaymentTitle(title, cardNames: cardNames, isCreditEntry: isCredit) {
            return cardPayment
        }
        if ActivityLedgerRules.isCreditAccount(accountType) && isCredit {
            return cardPayment
        }
        if isCredit || (category?.caseInsensitiveCompare("Income") == .orderedSame) {
            return income
        }
        return spend
    }

    private static func abs(_ value: Decimal) -> Decimal {
        value < 0 ? -value : value
    }
}
