//
//  TransactionCSVParser.swift
//  BillsAndBalance
//
//  Parses bank/credit card transaction CSV exports (Chase, Amex, Citi, etc.).
//  Best practice: use CSV export from your bank; PDF parsing is unreliable.
//

import Foundation

/// Shared type for both CSV and (legacy) PDF import.
struct ParsedStatementTransaction: Identifiable, Equatable {
    enum Kind: Equatable {
        case generic
        case billPay
        case purchase
        case sale
        case send
        case receive
        case deposit
        case withdrawal
    }

    let id = UUID()
    var date: Date
    var title: String
    var amount: Decimal
    /// true = payment/credit, false = purchase/debit
    var isCredit: Bool
    var btcAmount: Decimal? = nil
    var feeUSD: Decimal? = nil
    var btcPrice: Decimal? = nil
    var sourceReference: String? = nil
    var merchantName: String? = nil
    var externalId: String? = nil
    var statementEndingBalance: Decimal? = nil
    var kind: Kind = .generic
    var category: String? = nil
    var notes: String? = nil
    /// Object-ID URI of a confirmed counterpart ledger row on another account.
    var transferCounterpartURI: String? = nil
}

enum TransactionCSVParseError: LocalizedError {
    case invalidEncoding
    case emptyOrNoData
    case missingRequiredColumns
    case noValidTransactions

    var errorDescription: String? {
        switch self {
        case .invalidEncoding: return "Could not read the CSV file."
        case .emptyOrNoData: return "CSV is empty or has no data rows."
        case .missingRequiredColumns: return "CSV must have Date and Description (or Payee/Memo) and Amount columns."
        case .noValidTransactions: return "No valid transactions were found."
        }
    }
}

enum TransactionCSVParser {

    /// Parse CSV data into transactions. Supports common bank export column names and Strike statements.
    static func parse(data: Data) throws -> [ParsedStatementTransaction] {
        if StrikeCSVParser.isStrikeCSV(data) {
            return try StrikeCSVParser.parse(data: data)
        }

        guard let csvString = String(data: data, encoding: .utf8) else {
            throw TransactionCSVParseError.invalidEncoding
        }
        let lines = csvString.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard lines.count > 1 else {
            throw TransactionCSVParseError.emptyOrNoData
        }

        let header = parseCSVLine(lines[0])
        let headerLower = header.map { $0.lowercased() }

        let dateIdx = indexOf(headerLower, keys: ["date", "trans date", "post date", "transaction date", "posting date"])
        let descIdx = indexOf(headerLower, keys: ["description", "payee", "memo", "name", "details", "merchant", "reference"])
        let amountIdx = indexOf(headerLower, keys: ["amount"])
        let debitIdx = indexOf(headerLower, keys: ["debit", "debits"])
        let creditIdx = indexOf(headerLower, keys: ["credit", "credits"])
        let categoryIdx = indexOf(headerLower, keys: ["category"])
        let merchantIdx = indexOf(headerLower, keys: ["merchant", "merchant name", "description"])
        let externalIdx = indexOf(headerLower, keys: ["transaction id", "external id", "reference number", "fitid", "id"])
        let balanceIdx = indexOf(headerLower, keys: ["balance", "running balance", "statement balance"])

        let hasAmount = amountIdx != nil
        let hasDebitCredit = debitIdx != nil && creditIdx != nil

        guard dateIdx != nil, descIdx != nil, hasAmount || hasDebitCredit else {
            throw TransactionCSVParseError.missingRequiredColumns
        }

        var transactions: [ParsedStatementTransaction] = []
        for line in lines.dropFirst() {
            let fields = parseCSVLine(line)
            guard let tx = parseRow(
                fields: fields,
                dateIdx: dateIdx!,
                descIdx: descIdx!,
                amountIdx: amountIdx,
                debitIdx: debitIdx,
                creditIdx: creditIdx,
                categoryIdx: categoryIdx,
                merchantIdx: merchantIdx,
                externalIdx: externalIdx,
                balanceIdx: balanceIdx
            ) else { continue }
            transactions.append(tx)
        }

        guard !transactions.isEmpty else {
            throw TransactionCSVParseError.noValidTransactions
        }

        return transactions.sorted { $0.date < $1.date }
    }

    // MARK: - Helpers

    private static func indexOf(_ headerLower: [String], keys: [String]) -> Int? {
        for k in keys {
            if let i = headerLower.firstIndex(of: k) { return i }
        }
        return nil
    }

    private static func parseCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        for c in line {
            if c == "\"" {
                inQuotes.toggle()
            } else if c == "," && !inQuotes {
                fields.append(trimField(current))
                current = ""
            } else {
                current.append(c)
            }
        }
        fields.append(trimField(current))
        return fields
    }

    private static func trimField(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\"") && t.hasSuffix("\"") {
            t = String(t.dropFirst().dropLast())
        }
        return t.replacingOccurrences(of: "\"\"", with: "\"")
    }

    private static func parseDate(_ raw: String) -> Date? {
        CSVSupport.parseCalendarDate(raw)
    }

    private static func parseAmount(_ raw: String) -> Decimal? {
        let t = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "(", with: "-")
            .replacingOccurrences(of: ")", with: "")
        return Decimal(string: t)
    }

    private static func parseRow(
        fields: [String],
        dateIdx: Int,
        descIdx: Int,
        amountIdx: Int?,
        debitIdx: Int?,
        creditIdx: Int?,
        categoryIdx: Int?,
        merchantIdx: Int?,
        externalIdx: Int?,
        balanceIdx: Int?
    ) -> ParsedStatementTransaction? {
        guard fields.count > max(dateIdx, descIdx) else { return nil }
        guard let date = parseDate(fields[dateIdx]) else { return nil }
        let title = fields[descIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        var amount: Decimal = 0
        var isCredit = false

        if let ai = amountIdx, fields.count > ai {
            guard let a = parseAmount(fields[ai]) else { return nil }
            amount = a.magnitude
            isCredit = a <= 0 // negative amount = payment/credit in typical exports
        } else if let di = debitIdx, let ci = creditIdx, fields.count > max(di, ci) {
            let db = parseAmount(fields[di]) ?? 0
            let cr = parseAmount(fields[ci]) ?? 0
            if db > 0 && cr == 0 {
                amount = db
                isCredit = false
            } else if cr > 0 && db == 0 {
                amount = cr
                isCredit = true
            } else {
                return nil
            }
        } else {
            return nil
        }

        guard amount > 0 else { return nil }
        var category: String?
        if let ci = categoryIdx, fields.count > ci {
            let raw = fields[ci].trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                category = raw
            }
        }
        let merchant = field(fields, merchantIdx)
        let external = field(fields, externalIdx)
        let ending = balanceIdx.flatMap { index in fields.count > index ? parseAmount(fields[index]) : nil }
        return ParsedStatementTransaction(
            date: date,
            title: title,
            amount: amount,
            isCredit: isCredit,
            sourceReference: external,
            merchantName: merchant,
            externalId: external,
            statementEndingBalance: ending,
            category: category
        )
    }

    private static func field(_ fields: [String], _ index: Int?) -> String? {
        guard let index, fields.count > index else { return nil }
        let raw = fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }
}
