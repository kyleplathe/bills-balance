//
//  CategoryStyle.swift
//  BillsAndBalance
//
//  Stable color and icon for a category name. Charts, lists, and pickers
//  all read from here so Food stays orange whether it ranks first or eighth.
//

import SwiftUI
import UIKit

enum CategoryStyle {
    /// High-chroma tones aligned to Apple Card category hues (Food→orange,
    /// Travel→green, etc.) with matched lightness so weighted blends melt cleanly.
    private enum Tone {
        static let rose      = Color(red: 0.98, green: 0.28, blue: 0.42) // Healthcare (Apple red)
        static let coral     = Color(red: 1.00, green: 0.42, blue: 0.28) // Housing
        static let tangerine = Color(red: 1.00, green: 0.52, blue: 0.20) // Food (Apple orange)
        static let amber     = Color(red: 1.00, green: 0.78, blue: 0.18) // Shopping (Apple yellow)
        static let gold      = Color(red: 1.00, green: 0.68, blue: 0.16) // Utilities / tax
        static let emerald   = Color(red: 0.18, green: 0.82, blue: 0.48) // Travel (Apple green)
        static let jade      = Color(red: 0.12, green: 0.72, blue: 0.48) // Savings / Investments
        static let electric  = Color(red: 0.28, green: 0.52, blue: 1.00) // Transportation (Apple blue)
        static let azure     = Color(red: 0.30, green: 0.62, blue: 0.98) // Education
        static let violet    = Color(red: 0.62, green: 0.36, blue: 0.98) // Services / Insurance (Apple purple)
        static let orchid    = Color(red: 0.52, green: 0.40, blue: 0.96) // Debt / Business / Subscriptions
        static let hotPink   = Color(red: 1.00, green: 0.32, blue: 0.58) // Entertainment (Apple pink)
        static let blush     = Color(red: 0.98, green: 0.45, blue: 0.62) // Gifts
        static let cyan      = Color(red: 0.18, green: 0.82, blue: 0.92) // custom fallback
        static let teal      = Color(red: 0.12, green: 0.78, blue: 0.72) // Transfer / Personal Care
        static let mint      = Color(red: 0.22, green: 0.86, blue: 0.58) // Income
        static let muted     = Color(red: 0.52, green: 0.54, blue: 0.60) // Other
    }

    private static let customPalette: [Color] = [
        Tone.violet, Tone.cyan, Tone.tangerine, Tone.electric,
        Tone.hotPink, Tone.emerald, Tone.amber, Tone.orchid
    ]

    static func color(for name: String) -> Color {
        switch canonical(name) {
        case "Housing": return Tone.coral
        case "Utilities": return Tone.gold
        case "Food & Dining": return Tone.tangerine
        case "Transportation": return Tone.electric
        case "Healthcare": return Tone.rose
        case "Insurance": return Tone.violet
        case "Entertainment": return Tone.hotPink
        case "Shopping": return Tone.amber
        case "Personal Care": return Tone.teal
        case "Education": return Tone.azure
        case "Subscriptions": return Tone.orchid
        case "Debt Payment": return Tone.orchid
        case "Savings": return Tone.jade
        case "Investments": return Tone.jade
        case "Gifts & Donations": return Tone.blush
        case "Travel": return Tone.emerald
        case "Business": return Tone.violet
        case "Other", "Uncategorized", "": return Tone.muted
        case "Digital Wallet Fees": return Tone.gold
        case "Sales Tax": return Tone.gold
        case "Income": return Tone.mint
        case "Transfer": return Tone.teal
        default:
            return customPalette[stableIndex(for: name) % customPalette.count]
        }
    }

    static func icon(for name: String) -> String {
        switch canonical(name) {
        case "Housing": return "house"
        case "Utilities": return "bolt.fill"
        case "Food & Dining": return "fork.knife"
        case "Transportation": return "car"
        case "Healthcare": return "cross.case.fill"
        case "Insurance": return "shield.fill"
        case "Entertainment": return "tv.fill"
        case "Shopping": return "bag.fill"
        case "Personal Care": return "sparkles"
        case "Education": return "book.fill"
        case "Subscriptions": return "repeat"
        case "Debt Payment": return "creditcard"
        case "Savings": return "banknote.fill"
        case "Investments": return "chart.line.uptrend.xyaxis"
        case "Gifts & Donations": return "gift.fill"
        case "Travel": return "airplane"
        case "Business": return "briefcase.fill"
        case "Digital Wallet Fees": return "bitcoinsign.circle.fill"
        case "Sales Tax": return "percent"
        case "Income": return "arrow.down.circle.fill"
        case "Transfer": return "arrow.left.arrow.right"
        case "Other", "Uncategorized": return "questionmark.circle.fill"
        default:
            return iconFallback(for: name)
        }
    }

    /// Fallback spectrum when a bar has no category breakdown — Apple Card hue order
    /// (red → orange → yellow → green → blue → purple → pink) in the electric-sunset family.
    /// Long overlapping stops so colors melt instead of banding.
    static let appleCardSpectrum = LinearGradient(
        stops: [
            .init(color: Tone.rose,      location: 0.00),
            .init(color: Tone.tangerine, location: 0.14),
            .init(color: Tone.amber,     location: 0.28),
            .init(color: Tone.emerald,   location: 0.44),
            .init(color: Tone.electric,  location: 0.60),
            .init(color: Tone.violet,    location: 0.76),
            .init(color: Tone.hotPink,   location: 1.00),
        ],
        startPoint: .bottom,
        endPoint: .top
    )

    /// Decorative 2–3 color blend for compact chips. Uses the largest categories.
    static func compactGradient(categories: [(name: String, amount: Decimal)]) -> LinearGradient {
        valueWeightedGradient(categories: categories)
    }

    /// Vertical gradient whose color bands are sized by each category's share of spending.
    static func valueWeightedGradient(categories: [(name: String, amount: Decimal)]) -> LinearGradient {
        let positive = categories.filter { $0.amount > 0 }
        let total = positive.reduce(Decimal(0)) { $0 + $1.amount }
        guard !positive.isEmpty, total > 0 else {
            return LinearGradient(colors: [Color.gray.opacity(0.3)], startPoint: .bottom, endPoint: .top)
        }

        // Use the same color order in every bar and across every time period.
        let sorted = positive.sorted { lhs, rhs in
            let left = chartColorOrder(for: lhs.name)
            let right = chartColorOrder(for: rhs.name)
            if left != right { return left < right }
            return canonical(lhs.name) < canonical(rhs.name)
        }

        if sorted.count == 1 {
            let base = color(for: sorted[0].name)
            return LinearGradient(
                colors: [base, blended(base, with: .white, amount: 0.22)],
                startPoint: .bottom,
                endPoint: .top
            )
        }

        let totalValue = (total as NSDecimalNumber).doubleValue
        let shares = sorted.map { ($0.amount as NSDecimalNumber).doubleValue / totalValue }
        let colors = sorted.map { color(for: $0.name) }
        var stops: [Gradient.Stop] = [.init(color: colors[0], location: 0)]
        var cursor = 0.0

        for index in 0..<(sorted.count - 1) {
            cursor += shares[index]
            // Blend across each boundary, limiting the transition to adjacent bands.
            let halfTransition = min(shares[index], shares[index + 1]) * 0.5
            let start = cursor - halfTransition
            let end = cursor + halfTransition

            for step in 0...4 {
                let t = Double(step) / 4
                let eased = t * t * (3 - 2 * t)
                stops.append(
                    .init(
                        color: blended(colors[index], with: colors[index + 1], amount: eased),
                        location: min(1, max(0, start + (end - start) * t))
                    )
                )
            }
        }
        stops.append(.init(color: colors[colors.count - 1], location: 1))

        return LinearGradient(gradient: Gradient(stops: stops), startPoint: .bottom, endPoint: .top)
    }

    private static func chartColorOrder(for name: String) -> Double {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color(for: name)).getHue(
            &hue, saturation: &saturation, brightness: &brightness, alpha: &alpha
        ) else { return 3 }
        if saturation < 0.2 { return 2 }
        // Start with red, then orange, yellow, green, cyan, blue, purple, and pink.
        return hue >= 0.96 ? Double(hue) - 1 : Double(hue)
    }

    private static func blended(_ first: Color, with second: Color, amount: Double) -> Color {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard UIColor(first).getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              UIColor(second).getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else {
            return amount < 0.5 ? first : second
        }
        let t = CGFloat(amount)
        return Color(
            red: Double(r1 + (r2 - r1) * t),
            green: Double(g1 + (g2 - g1) * t),
            blue: Double(b1 + (b2 - b1) * t),
            opacity: Double(a1 + (a2 - a1) * t)
        )
    }

    static func canonical(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = [
            "Housing", "Utilities", "Food & Dining", "Transportation", "Healthcare",
            "Insurance", "Entertainment", "Shopping", "Personal Care", "Education",
            "Subscriptions", "Debt Payment", "Savings", "Investments", "Gifts & Donations",
            "Travel", "Business", "Other", "Uncategorized", "Digital Wallet Fees",
            "Sales Tax", "Income", "Transfer"
        ]
        return known.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
    }

    private static func stableIndex(for name: String) -> Int {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var hash = 0
        for scalar in key.unicodeScalars {
            hash = hash &* 31 &+ Int(scalar.value)
        }
        return abs(hash)
    }

    private static func iconFallback(for name: String) -> String {
        let lowercased = name.lowercased()
        if lowercased.contains("credit") || lowercased.contains("debt") { return "creditcard" }
        if lowercased.contains("housing") || lowercased.contains("rent") || lowercased.contains("mortgage") { return "house" }
        if lowercased.contains("food") || lowercased.contains("dining") || lowercased.contains("grocery") { return "fork.knife" }
        if lowercased.contains("transport") || lowercased.contains("fuel") { return "car" }
        if lowercased.contains("utilit") || lowercased.contains("electric") || lowercased.contains("internet") { return "bolt.fill" }
        if lowercased.contains("health") || lowercased.contains("medical") { return "cross.case.fill" }
        if lowercased.contains("insurance") { return "shield.fill" }
        if lowercased.contains("entertainment") { return "tv.fill" }
        if lowercased.contains("shop") { return "bag.fill" }
        if lowercased.contains("education") { return "book.fill" }
        if lowercased.contains("subscription") { return "repeat" }
        if lowercased.contains("saving") { return "banknote.fill" }
        if lowercased.contains("invest") { return "chart.line.uptrend.xyaxis" }
        if lowercased.contains("gift") || lowercased.contains("donation") { return "gift.fill" }
        if lowercased.contains("travel") { return "airplane" }
        if lowercased.contains("business") { return "briefcase.fill" }
        return "dollarsign.circle.fill"
    }
}
