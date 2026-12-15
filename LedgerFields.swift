import CoreData
import Foundation

struct AccountEditorResult {
    var name: String
    var type: String
    var startingBalance: Decimal
    var isHidden: Bool
    var currency: String
    var btcDisplayFormat: String
    var feePercentage: Decimal
    var startingBalanceUSD: Decimal?
    var startingBalanceBTCPrice: Decimal?
    var reserve: Decimal
    var scope: String
    var institution: String
    var last4: String
    var creditLimit: Decimal?
    var statementDay: Int?
    var paymentDueDay: Int?
    var aliases: [String]
}

extension Account {
    var accountScope: String {
        get {
            let raw = value(forKey: "scope") as? String
            return (raw?.isEmpty == false) ? raw! : "personal"
        }
        set { setValue(newValue, forKey: "scope") }
    }

    var institutionValue: String {
        get { value(forKey: "institution") as? String ?? "" }
        set { setValue(newValue.isEmpty ? nil : newValue, forKey: "institution") }
    }

    var last4Value: String {
        get { value(forKey: "last4") as? String ?? "" }
        set { setValue(newValue.isEmpty ? nil : newValue, forKey: "last4") }
    }

    var plaidAccountIdValue: String? {
        get { value(forKey: "plaidAccountId") as? String }
        set { setValue(newValue, forKey: "plaidAccountId") }
    }

    var creditLimitDecimal: Decimal? {
        get { (value(forKey: "creditLimit") as? NSDecimalNumber)?.decimalValue }
        set { setValue(newValue.map { NSDecimalNumber(decimal: $0) }, forKey: "creditLimit") }
    }

    var statementDayValue: Int? {
        get { optionalInt("statementDay") }
        set { setOptionalInt(newValue, key: "statementDay") }
    }

    var paymentDueDayValue: Int? {
        get { optionalInt("paymentDueDay") }
        set { setOptionalInt(newValue, key: "paymentDueDay") }
    }

    var aliases: [String] {
        get {
            guard let raw = value(forKey: "aliasesJSON") as? String,
                  let data = raw.data(using: .utf8),
                  let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
            return names
        }
        set {
            let cleaned = newValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if cleaned.isEmpty {
                setValue(nil, forKey: "aliasesJSON")
            } else if let data = try? JSONEncoder().encode(cleaned), let raw = String(data: data, encoding: .utf8) {
                setValue(raw, forKey: "aliasesJSON")
            }
        }
    }

    func applyProfile(_ result: AccountEditorResult) {
        accountScope = result.scope == "business" ? "business" : "personal"
        institutionValue = result.institution
        last4Value = result.last4
        creditLimitDecimal = result.creditLimit
        statementDayValue = result.type.lowercased() == "credit" ? result.statementDay : nil
        paymentDueDayValue = result.type.lowercased() == "credit" ? result.paymentDueDay : nil
        aliases = result.type.lowercased() == "credit" ? result.aliases : aliases
        updatedAt = Date()
    }

    private func optionalInt(_ key: String) -> Int? {
        if let value = value(forKey: key) as? Int16, value != 0 { return Int(value) }
        if let value = value(forKey: key) as? Int, value != 0 { return value }
        if let value = value(forKey: key) as? NSNumber, value.intValue != 0 { return value.intValue }
        return nil
    }

    private func setOptionalInt(_ value: Int?, key: String) {
        if let value, (1...31).contains(value) {
            setValue(Int16(value), forKey: key)
        } else {
            setValue(nil, forKey: key)
        }
    }
}

extension LedgerEntry {
    /// JSON shape for `sales_tax_amount`. Null is unknown, zero is exempt, and a positive amount is already included in `amount`.
    struct Remote: Codable, Equatable {
        var salesTaxAmount: Decimal?

        init(salesTaxAmount: Decimal? = nil) {
            self.salesTaxAmount = salesTaxAmount
        }

        enum CodingKeys: String, CodingKey {
            case salesTaxAmount = "sales_tax_amount"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.salesTaxAmount), try !container.decodeNil(forKey: .salesTaxAmount) else {
                salesTaxAmount = nil
                return
            }
            if let text = try? container.decode(String.self, forKey: .salesTaxAmount) {
                salesTaxAmount = MoneyFormatting.storageDecimal(fromJSON: text)
                return
            }
            let number = try container.decode(Double.self, forKey: .salesTaxAmount)
            salesTaxAmount = MoneyFormatting.storageDecimal(fromJSON: number)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let salesTaxAmount {
                try container.encode(MoneyFormatting.plainStorageString(salesTaxAmount), forKey: .salesTaxAmount)
            } else {
                try container.encodeNil(forKey: .salesTaxAmount)
            }
        }
    }

    var storedKind: String {
        get {
            let raw = (value(forKey: "kind") as? String) ?? ""
            return raw.isEmpty ? LedgerKind.spend : raw
        }
        set { setValue(newValue, forKey: "kind") }
    }

    var merchantNameValue: String {
        get { value(forKey: "merchantName") as? String ?? "" }
        set { setValue(newValue.isEmpty ? nil : newValue, forKey: "merchantName") }
    }

    var externalIdValue: String? {
        get { value(forKey: "externalId") as? String }
        set { setValue(newValue.flatMap { $0.isEmpty ? nil : $0 }, forKey: "externalId") }
    }

    var sourceValue: String {
        get {
            let raw = (value(forKey: "source") as? String) ?? ""
            return raw.isEmpty ? "manual" : raw
        }
        set { setValue(newValue, forKey: "source") }
    }

    var pendingFlag: Bool {
        get { value(forKey: "pending") as? Bool ?? false }
        set { setValue(newValue, forKey: "pending") }
    }

    var transferGroupIdValue: UUID? {
        get { value(forKey: "transferGroupId") as? UUID }
        set { setValue(newValue, forKey: "transferGroupId") }
    }

    var isBusinessExpenseFlag: Bool {
        get { value(forKey: "isBusinessExpense") as? Bool ?? false }
        set { setValue(newValue, forKey: "isBusinessExpense") }
    }

    var taxCategoryValue: String {
        get { value(forKey: "taxCategory") as? String ?? "" }
        set { setValue(newValue.isEmpty ? nil : newValue, forKey: "taxCategory") }
    }

    var receiptNoteValue: String {
        get { value(forKey: "receiptNote") as? String ?? "" }
        set { setValue(newValue.isEmpty ? nil : newValue, forKey: "receiptNote") }
    }

    var displayMerchant: String {
        let merchant = merchantNameValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !merchant.isEmpty { return merchant }
        return StatementImportMatching.normalizeTitle(title ?? "")
    }

    func assignKind(explicit: String?, cardNames: [String]) {
        if let explicit, !explicit.isEmpty {
            storedKind = explicit
            return
        }
        storedKind = LedgerKind.suggestedKind(
            accountType: account?.type,
            isCredit: isCredit,
            title: title ?? "",
            category: category,
            notes: notes,
            cardNames: cardNames
        )
    }
}

enum LedgerLocalMigration {
    private static let flag = "ledgerKindBackfill.v1"

    static func bootstrap(context: NSManagedObjectContext, cardNames: [String], customCategories: [String]) {
        backfillKinds(context: context, cardNames: cardNames)
        copyCategories(context: context, names: customCategories)
        copyCardAliases(context: context, cardNames: cardNames)
        if context.hasChanges {
            try? context.save()
        }
    }

    private static func backfillKinds(context: NSManagedObjectContext, cardNames: [String]) {
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        let entries = (try? context.fetch(request)) ?? []
        for entry in entries {
            let current = (entry.value(forKey: "kind") as? String) ?? ""
            if current.isEmpty || current == LedgerKind.spend {
                entry.assignKind(explicit: nil, cardNames: cardNames)
            }
            if entry.account?.accountScope == "business", entry.value(forKey: "isBusinessExpense") == nil {
                entry.isBusinessExpenseFlag = true
            }
        }
        UserDefaults.standard.set(true, forKey: flag)
    }

    private static func copyCategories(context: NSManagedObjectContext, names: [String]) {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CategoryRecord")
        let existing = (try? context.fetch(request)) ?? []
        let known = Set(existing.compactMap { ($0.value(forKey: "name") as? String)?.lowercased() })
        for name in names {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !known.contains(trimmed.lowercased()) else { continue }
            let row = NSEntityDescription.insertNewObject(forEntityName: "CategoryRecord", into: context)
            row.setValue(UUID(), forKey: "id")
            row.setValue(trimmed, forKey: "name")
            row.setValue(false, forKey: "isDefault")
            row.setValue(Date(), forKey: "createdAt")
            row.setValue(Date(), forKey: "updatedAt")
        }
    }

    private static func copyCardAliases(context: NSManagedObjectContext, cardNames: [String]) {
        guard !cardNames.isEmpty else { return }
        let request = NSFetchRequest<Account>(entityName: "Account")
        let accounts = ((try? context.fetch(request)) ?? []).filter { ActivityLedgerRules.isCreditAccount($0.type) }
        var unused = cardNames
        for account in accounts {
            let name = account.name ?? ""
            let matches = unused.filter { card in
                name.caseInsensitiveCompare(card) == .orderedSame || name.lowercased().contains(card.lowercased())
            }
            if !matches.isEmpty {
                account.aliases = Array(Set(account.aliases + matches)).sorted()
                unused.removeAll { card in matches.contains { $0.caseInsensitiveCompare(card) == .orderedSame } }
            }
        }
        if unused.count == cardNames.count, accounts.count == 1, let only = accounts.first {
            only.aliases = Array(Set(only.aliases + unused)).sorted()
        }
    }
}
