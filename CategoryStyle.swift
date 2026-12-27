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

    /// One gradient implementation shared by the Balance and Reports charts.
    /// Similar category colors are combined into a fixed palette, ordered from
    /// warm colors at the bottom to cool colors and pink at the top.
    static func chartGradient(categories: [(name: String, amount: Decimal)]) -> LinearGradient {
        let segments = chartSegments(categories: categories)
        guard let first = segments.first else {
            return LinearGradient(
                colors: [Color.gray.opacity(0.3), Color.gray.opacity(0.3)],
                startPoint: .bottom,
                endPoint: .top
            )
        }
        if segments.count == 1 {
            let base = first.color.rgb
            let top = base.mixed(with: RGB(r: 1, g: 1, b: 1), amount: 0.16)
            return LinearGradient(
                colors: [base.color, top.color],
                startPoint: .bottom,
                endPoint: .top
            )
        }

        let total = segments.reduce(0) { $0 + $1.amount }
        var stops: [Gradient.Stop] = [.init(color: first.color.rgb.color, location: 0)]
        var cursor = 0.0

        for index in 0..<(segments.count - 1) {
            let current = segments[index]
            let next = segments[index + 1]
            let currentShare = current.amount / total
            let nextShare = next.amount / total
            cursor += currentShare

            // Keep each category color recognizable while blending smoothly at boundaries.
            let start = cursor - currentShare * 0.4
            let end = cursor + nextShare * 0.4
            for step in 0...6 {
                let t = Double(step) / 6
                let eased = t * t * (3 - 2 * t)
                let color = current.color.rgb.mixed(with: next.color.rgb, amount: eased)
                stops.append(.init(color: color.color, location: min(1, start + (end - start) * t)))
            }
        }

        if let last = segments.last {
            stops.append(.init(color: last.color.rgb.color, location: 1))
        }
        return LinearGradient(
            gradient: Gradient(stops: stops),
            startPoint: .bottom,
            endPoint: .top
        )
    }

    /// Chart colors from bottom to top, independent of spending rank.
    static func chartColors(categories: [(name: String, amount: Decimal)]) -> [Color] {
        chartSegments(categories: categories).map { $0.color.rgb.color }
    }

    private enum ChartColor: Int, CaseIterable {
        case red, coral, orange, yellow, green, teal, blue, purple, pink, gray

        var rgb: RGB {
            switch self {
            case .red: return RGB(Tone.rose)
            case .coral: return RGB(Tone.coral)
            case .orange: return RGB(Tone.tangerine)
            case .yellow: return RGB(Tone.amber)
            case .green: return RGB(Tone.emerald)
            case .teal: return RGB(Tone.teal)
            case .blue: return RGB(Tone.electric)
            case .purple: return RGB(Tone.violet)
            case .pink: return RGB(Tone.hotPink)
            case .gray: return RGB(Tone.muted)
            }
        }

        init(category: String) {
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            var alpha: CGFloat = 0
            guard UIColor(CategoryStyle.color(for: category)).getHue(
                &hue, saturation: &saturation, brightness: &brightness, alpha: &alpha
            ), saturation >= 0.2 else {
                self = .gray
                return
            }
            switch hue {
            case 0.955...1, 0..<0.015: self = .red
            case 0.015..<0.05: self = .coral
            case 0.05..<0.09: self = .orange
            case 0.09..<0.20: self = .yellow
            case 0.20..<0.46: self = .green
            case 0.46..<0.56: self = .teal
            case 0.56..<0.66: self = .blue
            case 0.66..<0.85: self = .purple
            default: self = .pink
            }
        }
    }

    private struct ChartSegment {
        let color: ChartColor
        var amount: Double
    }

    private static func chartSegments(categories: [(name: String, amount: Decimal)]) -> [ChartSegment] {
        var amounts: [ChartColor: Double] = [:]
        for category in categories where category.amount > 0 {
            let value = (category.amount as NSDecimalNumber).doubleValue
            guard value.isFinite, value > 0 else { continue }
            amounts[ChartColor(category: category.name), default: 0] += value
        }

        var segments = ChartColor.allCases.compactMap { color -> ChartSegment? in
            guard let amount = amounts[color], amount > 0 else { return nil }
            return ChartSegment(color: color, amount: amount)
        }
        let total = segments.reduce(0) { $0 + $1.amount }
        guard total > 0 else { return [] }

        // Avoid thin, noisy stripes while preserving the bar's total value.
        while segments.count > 1 {
            guard let smallest = segments.indices.min(by: {
                segments[$0].amount < segments[$1].amount
            }) else { break }
            if segments.count <= 5 && segments[smallest].amount / total >= 0.06 {
                break
            }

            let removed = segments.remove(at: smallest)
            let source = removed.color.rgb.lab
            guard let target = segments.indices.min(by: {
                segments[$0].color.rgb.lab.distance(to: source)
                    < segments[$1].color.rgb.lab.distance(to: source)
            }) else { break }
            segments[target].amount += removed.amount
        }
        return segments
    }

    private struct Lab {
        var l: Double
        var a: Double
        var b: Double

        func distance(to other: Lab) -> Double {
            let dl = l - other.l
            let da = a - other.a
            let db = b - other.b
            return dl * dl + da * da + db * db
        }
    }

    private struct RGB {
        var r: Double
        var g: Double
        var b: Double

        init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(_ color: Color) {
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 0
            UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            self.init(r: Double(red), g: Double(green), b: Double(blue))
        }

        var color: Color {
            Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
        }

        // OKLab interpolation preserves brightness and reduces muddy intermediate colors.
        var lab: Lab {
            let red = RGB.linear(r)
            let green = RGB.linear(g)
            let blue = RGB.linear(b)
            let l = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
            let m = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
            let s = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
            return Lab(
                l: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                a: 1.9779984951 * l - 2.4285923522 * m + 0.4505937099 * s,
                b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            )
        }

        func mixed(with other: RGB, amount: Double) -> RGB {
            let start = lab
            let end = other.lab
            let l = start.l + (end.l - start.l) * amount
            let a = start.a + (end.a - start.a) * amount
            let b = start.b + (end.b - start.b) * amount

            let lRoot = l + 0.3963377774 * a + 0.2158037573 * b
            let mRoot = l - 0.1055613458 * a - 0.0638541728 * b
            let sRoot = l - 0.0894841775 * a - 1.2914855480 * b
            let ll = lRoot * lRoot * lRoot
            let mm = mRoot * mRoot * mRoot
            let ss = sRoot * sRoot * sRoot

            let red = 4.0767416621 * ll - 3.3077115913 * mm + 0.2309699292 * ss
            let green = -1.2684380046 * ll + 2.6097574011 * mm - 0.3413193965 * ss
            let blue = -0.0041960863 * ll - 0.7034186147 * mm + 1.7076147010 * ss
            return RGB(r: RGB.encoded(red), g: RGB.encoded(green), b: RGB.encoded(blue))
        }

        private static func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        private static func encoded(_ value: Double) -> Double {
            let clamped = min(1, max(0, value))
            return clamped <= 0.0031308
                ? 12.92 * clamped
                : 1.055 * pow(clamped, 1 / 2.4) - 0.055
        }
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
