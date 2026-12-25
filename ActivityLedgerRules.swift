import Foundation

/// Paired debit/credit created by an in-app account transfer.
enum LedgerTransfer {
    static let category = "Transfer"
    private static let markerKey = "__TRANSFER_ID__:"

    static func isCreditAccount(_ type: String?) -> Bool {
        ActivityLedgerRules.isCreditAccount(type)
    }

    static func isTransfer(category: String?, title: String) -> Bool {
        if let category, category.caseInsensitiveCompare(Self.category) == .orderedSame {
            return true
        }
        let lower = title.lowercased()
        return lower.contains("transfer to") || lower.contains("transfer from")
    }

    static func debitTitle(toAccountName: String, toIsCreditAccount: Bool) -> String {
        toIsCreditAccount ? "Payment to \(toAccountName)" : "Transfer to \(toAccountName)"
    }

    static func creditTitle(fromAccountName: String, fromIsCreditAccount: Bool) -> String {
        fromIsCreditAccount ? "Payment from \(fromAccountName)" : "Transfer from \(fromAccountName)"
    }

    /// Title for mixed-account lists (Balance Recent): this account, matching the signed amount.
    static func mixedListTitle(
        accountName: String,
        isCredit: Bool,
        storedTitle: String,
        accountIsCreditAccount: Bool
    ) -> String {
        let usePayment = accountIsCreditAccount || storedTitle.localizedCaseInsensitiveContains("payment")
        if isCredit {
            return usePayment ? "Payment to \(accountName)" : "Transfer to \(accountName)"
        }
        return usePayment ? "Payment from \(accountName)" : "Transfer from \(accountName)"
    }

    static func appendingPairId(to notes: String?, pairId: UUID) -> String {
        let marker = "\u{200B}\(markerKey)\(pairId.uuidString)\u{200B}"
        let existing = notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existing.contains(markerKey) { return notes ?? marker }
        return existing.isEmpty ? marker : "\(existing)\n\(marker)"
    }

    static func pairId(from notes: String?) -> UUID? {
        guard let notes, let range = notes.range(of: markerKey) else { return nil }
        let hex = notes[range.upperBound...].prefix(36)
        return UUID(uuidString: String(hex))
    }

    static func searchToken(for pairId: UUID) -> String {
        "\(markerKey)\(pairId.uuidString)"
    }
}

/// Account-type buckets for cash flow versus net worth.
enum AccountClassification {
    static func normalizedType(_ type: String?) -> String {
        (type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Property held as a long-term asset, not spendable cash.
    static func isLongTermAsset(_ type: String?) -> Bool {
        let value = normalizedType(type)
        return value == "real estate" || value == "property"
    }

    /// Mortgage, installment loan, or other long-term loan. Credit cards stay in their own bucket.
    static func isLongTermLiability(_ type: String?) -> Bool {
        let value = normalizedType(type)
        return value == "mortgage" || value == "loan" || value == "installment loan"
    }

    static func isInvestment(_ type: String?) -> Bool {
        normalizedType(type) == "investment"
    }

    /// Checking, savings, cash, wallets, and investments. Credit, property, and loans stay out.
    static func countsTowardCashFlow(_ type: String?) -> Bool {
        !ActivityLedgerRules.isCreditAccount(type)
            && !isLongTermAsset(type)
            && !isLongTermLiability(type)
    }
}

/// How Activity totals treat checking vs credit-card ledger rows so importing both does not double-count.
enum ActivityLedgerRules {
    static func isCreditAccount(_ type: String?) -> Bool {
        (type ?? "").lowercased() == "credit"
    }

    static func isCardPaymentTitle(_ title: String, cardNames: [String], isCreditEntry: Bool) -> Bool {
        let titleLower = title.lowercased()
        if titleLower.contains("credit card payment") { return true }
        if titleLower.contains("credit card") && titleLower.contains("payment") { return true }
        if titleLower.contains("credit crd") { return true }
        for cardName in cardNames where !cardName.isEmpty {
            let cardLower = cardName.lowercased()
            if titleLower.contains(cardLower) && (titleLower.contains("payment") || titleLower.contains("epay") || isCreditEntry) {
                return true
            }
        }
        return false
    }

    static func isCardSpendingTitle(_ title: String, cardNames: [String], isCreditEntry: Bool) -> Bool {
        if isCardPaymentTitle(title, cardNames: cardNames, isCreditEntry: isCreditEntry) { return false }
        let titleLower = title.lowercased()
        if titleLower.contains("credit card") && !titleLower.contains("payment") { return true }
        guard !isCreditEntry else { return false }
        for cardName in cardNames where !cardName.isEmpty {
            if titleLower.contains(cardName.lowercased()) && !titleLower.contains("payment") {
                return true
            }
        }
        return false
    }

    /// True when the suggested kind belongs in spending (purchases, fees, and refunds that net).
    static func includeInTotals(accountType: String?, isCredit: Bool, title: String, cardNames: [String], category: String? = nil, notes: String? = nil) -> Bool {
        let kind = LedgerKind.suggestedKind(
            accountType: accountType,
            isCredit: isCredit,
            title: title,
            category: category,
            notes: notes,
            cardNames: cardNames
        )
        return LedgerKind.countsAsSpending(kind)
    }
}

/// Groups category transactions by payee/bill title for Activity drill-in.
enum CategoryPayeeGrouping {
    static func key(for title: String?) -> String {
        (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func displayTitle(for title: String?) -> String {
        let trimmed = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    struct Group<Item> {
        let title: String
        let amount: Decimal
        let items: [Item]
    }

    static func groups<Item>(
        _ items: [Item],
        title: (Item) -> String?,
        amount: (Item) -> Decimal,
        date: (Item) -> Date,
        amountDescending: Bool = true
    ) -> [Group<Item>] {
        var buckets: [String: (title: String, amount: Decimal, date: Date, items: [Item])] = [:]
        for item in items {
            let rawTitle = title(item)
            let bucketKey = key(for: rawTitle)
            let display = displayTitle(for: rawTitle)
            let itemDate = date(item)
            let itemAmount = amount(item)
            if var existing = buckets[bucketKey] {
                existing.amount += itemAmount
                existing.items.append(item)
                if itemDate >= existing.date {
                    existing.date = itemDate
                }
                existing.title = preferredDisplayTitle(existing.title, display)
                buckets[bucketKey] = existing
            } else {
                buckets[bucketKey] = (display, itemAmount, itemDate, [item])
            }
        }
        return buckets.values
            .sorted { lhs, rhs in
                if lhs.amount != rhs.amount {
                    return amountDescending ? lhs.amount > rhs.amount : lhs.amount < rhs.amount
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            .map { bucket in
                Group(
                    title: bucket.title,
                    amount: bucket.amount,
                    items: bucket.items.sorted { date($0) > date($1) }
                )
            }
    }

    private static func preferredDisplayTitle(_ current: String, _ candidate: String) -> String {
        let currentHasCaps = current.rangeOfCharacter(from: .uppercaseLetters) != nil
        let candidateHasCaps = candidate.rangeOfCharacter(from: .uppercaseLetters) != nil
        if candidateHasCaps && !currentHasCaps { return candidate }
        return current
    }
}

/// Credit-card chip math: owed is shown as a positive amount, utilization is one decimal.
enum CreditCardTotals {
    static func owed(balance: Decimal) -> Decimal {
        max(.zero, -balance)
    }

    /// True when a card can contribute to utilization. Missing, zero, and negative limits stay out.
    static func hasPositiveCreditLimit(_ creditLimit: Decimal?) -> Bool {
        (creditLimit ?? 0) > 0
    }

    /// Utilization uses only cards with a positive limit. Headline owed still sums every card separately.
    static func utilizationTotals(
        from cards: [(owed: Decimal, creditLimit: Decimal?)]
    ) -> (owed: Decimal, combinedLimit: Decimal) {
        cards.reduce(into: (owed: Decimal.zero, combinedLimit: Decimal.zero)) { totals, card in
            guard hasPositiveCreditLimit(card.creditLimit), let limit = card.creditLimit else { return }
            totals.owed += card.owed
            totals.combinedLimit += limit
        }
    }

    static func utilizationPercent(owed: Decimal, combinedLimit: Decimal) -> Decimal? {
        guard combinedLimit > 0 else { return nil }
        var percent = (owed / combinedLimit) * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &percent, 1, .plain)
        return rounded
    }

    static func percentText(_ percent: Decimal) -> String {
        percent.formatted(.number.precision(.fractionLength(1)))
    }

    /// Whole-dollar limits drop the trailing cents so a $3,600 limit reads as $3,600.
    static func limitText(_ limit: Decimal) -> String {
        var source = limit
        var whole = Decimal()
        NSDecimalRound(&whole, &source, 0, .plain)
        if whole == limit {
            return limit.formatted(.currency(code: "USD").precision(.fractionLength(0)))
        }
        return limit.formatted(.currency(code: "USD"))
    }

    static func subtitle(owed: Decimal, combinedLimit: Decimal, cardCount: Int) -> String {
        guard combinedLimit > 0, let percent = utilizationPercent(owed: owed, combinedLimit: combinedLimit) else {
            let noun = cardCount == 1 ? "Card" : "Cards"
            return "\(cardCount) \(noun)"
        }
        return "\(percentText(percent))% of \(limitText(combinedLimit)) limit"
    }
}
