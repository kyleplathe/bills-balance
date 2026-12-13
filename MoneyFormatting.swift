//
//  MoneyFormatting.swift
//  BillsAndBalance
//
//  Parse and format money input for USD, sats, BTC, and percentages.
//

import Foundation
import CoreFoundation
import UIKit

enum MoneyKind: Equatable {
    case usd
    case sats
    case bitcoin
    case percent

    var prefix: String? {
        switch self {
        case .usd: return "$"
        case .sats, .bitcoin: return "₿"
        case .percent: return nil
        }
    }

    var placeholder: String {
        switch self {
        case .usd: return "0.00"
        case .sats: return "0"
        case .bitcoin: return "0.00000000"
        case .percent: return "0.000"
        }
    }

    var keyboard: UIKeyboardType {
        switch self {
        case .sats, .usd: return .numberPad
        case .bitcoin, .percent: return .decimalPad
        }
    }
}

enum MoneyFormatting {
    static func parse(_ text: String, kind: MoneyKind = .usd) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch kind {
        case .sats:
            let cleaned = trimmed.replacingOccurrences(of: "[^0-9]", with: "", options: .regularExpression)
            guard !cleaned.isEmpty else { return nil }
            return Decimal(string: cleaned)
        case .usd, .bitcoin, .percent:
            var cleaned = trimmed.replacingOccurrences(of: "[^0-9.]", with: "", options: .regularExpression)
            let parts = cleaned.components(separatedBy: ".")
            if parts.count > 2 {
                cleaned = parts[0] + "." + parts.dropFirst().joined()
            }
            guard !cleaned.isEmpty, cleaned != "." else { return nil }
            return Decimal(string: cleaned)
        }
    }

    /// Satoshi scale. USD cents, fee rates, and BTC prices all sit inside 8 places,
    /// and binary residue from a `Double` (`66.15000000000001`, `79.98999999999999`)
    /// rounds away at this scale without touching a real satoshi.
    static let storageScale = 8

    /// Round half away from zero to `scale` digits after the decimal point.
    static func quantize(_ value: Decimal, scale: Int) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, scale, .plain)
        return result
    }

    /// Decode a Supabase/JSON money value into a base-10 decimal.
    ///
    /// PostgREST numeric columns parsed by `JSONSerialization` arrive as
    /// `Double`-backed `NSNumber`s. `NSNumber.decimalValue` keeps the IEEE 754
    /// expansion, which is what the Bills list was printing. Strings are parsed
    /// in the POSIX locale (the wire format) and then quantized the same way,
    /// so a value already stored as `66.15000000000001` heals on the next pull.
    /// BTC amounts stay exact through 8 decimal places.
    static func storageDecimal(fromJSON value: Any?) -> Decimal? {
        guard let value, !(value is NSNull) else { return nil }

        let parsed: Decimal?
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let posix = Locale(identifier: "en_US_POSIX")
            parsed = Decimal(string: trimmed, locale: posix) ?? Decimal(string: trimmed)
        } else if let number = value as? NSNumber {
            // JSON `true` is an NSNumber, and so are 0 and 1. `is Bool` is true
            // for those integers on some Foundation versions, which would drop a
            // $0 or $1 amount. Only a real boolean is rejected.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            parsed = number.decimalValue
        } else {
            parsed = nil
        }
        guard let parsed else { return nil }
        return quantize(parsed, scale: storageScale)
    }

    /// Plain decimal for cloud payloads. No grouping, no currency symbol, no binary tail.
    static func plainStorageString(_ value: Decimal) -> String {
        let normalized = quantize(value, scale: storageScale)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = storageScale
        return formatter.string(from: normalized as NSDecimalNumber)
            ?? NSDecimalNumber(decimal: normalized).stringValue
    }

    static func format(_ value: Decimal, kind: MoneyKind, includeSymbol: Bool = false) -> String {
        switch kind {
        case .usd:
            // Round before formatting so an already-synced noisy Core Data value
            // displays as `$66.15` / `$79.99` / `$62.10` without waiting for another pull.
            let rounded = quantize(value, scale: 2)
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            formatter.usesGroupingSeparator = true
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 2
            let body = formatter.string(from: rounded as NSDecimalNumber) ?? paddedPlainUSD(rounded)
            return includeSymbol ? "$\(body)" : body
        case .sats:
            let satsInt = (value as NSDecimalNumber).intValue
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            formatter.usesGroupingSeparator = true
            formatter.maximumFractionDigits = 0
            return formatter.string(from: NSNumber(value: satsInt)) ?? "\(satsInt)"
        case .bitcoin:
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            formatter.usesGroupingSeparator = true
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 8
            return formatter.string(from: value as NSDecimalNumber) ?? "\(value)"
        case .percent:
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 3
            return formatter.string(from: value as NSDecimalNumber) ?? "\(value)"
        }
    }

    static func formatForDisplay(_ text: String, kind: MoneyKind) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        guard let value = parse(text, kind: kind) else { return text }
        return format(value, kind: kind)
    }

    /// ATM-style USD entry: digits are cents. `"1234"` → `"12.34"`.
    static func applyUSDCentsInput(_ text: String) -> String {
        let digits = text.replacingOccurrences(of: "[^0-9]", with: "", options: .regularExpression)
        if digits.isEmpty { return "" }
        let limited = String(digits.prefix(12))
        guard let cents = Decimal(string: limited) else { return "" }
        return format(cents / 100, kind: .usd)
    }

    static func currencyString(_ amount: Decimal) -> String {
        format(amount, kind: .usd, includeSymbol: true)
    }

    /// `62.1` → `62.10`, used only when `NumberFormatter` cannot build the body.
    private static func paddedPlainUSD(_ value: Decimal) -> String {
        let negative = value < 0
        let absolute = NSDecimalNumber(decimal: negative ? -value : value).stringValue
        let body: String
        if let dot = absolute.firstIndex(of: ".") {
            let fraction = absolute[absolute.index(after: dot)...]
            if fraction.count >= 2 {
                body = absolute
            } else {
                body = absolute + String(repeating: "0", count: 2 - fraction.count)
            }
        } else {
            body = absolute + ".00"
        }
        return negative ? "-" + body : body
    }

    static func btc(fromSats sats: Decimal) -> Decimal {
        sats / 100_000_000
    }

    static func sats(fromBTC btc: Decimal) -> Decimal {
        btc * 100_000_000
    }

    /// Interprets a sats or BTC text field as a BTC amount.
    static func btcAmount(fromInput text: String, displayFormat: String) -> Decimal? {
        if displayFormat == "sats" {
            guard let sats = parse(text, kind: .sats), sats > 0 else { return nil }
            return btc(fromSats: sats)
        }
        guard let btc = parse(text, kind: .bitcoin), btc > 0 else { return nil }
        return btc
    }

    static func displayString(forBTC btc: Decimal, displayFormat: String) -> String {
        if displayFormat == "sats" {
            return format(sats(fromBTC: btc), kind: .sats)
        }
        return format(btc, kind: .bitcoin)
    }

    static func kindForBTCDisplay(_ displayFormat: String) -> MoneyKind {
        displayFormat == "sats" ? .sats : .bitcoin
    }
}
