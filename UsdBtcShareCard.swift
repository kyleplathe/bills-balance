import SwiftUI
import UniformTypeIdentifiers

let bitcoinOrange = Color(red: 0.969, green: 0.576, blue: 0.102)
let bitcoinVoid = Color(red: 7 / 255, green: 8 / 255, blue: 10 / 255)
let bitcoinPanel = Color(red: 16 / 255, green: 18 / 255, blue: 24 / 255)
let bitcoinRed = Color(red: 220 / 255, green: 38 / 255, blue: 38 / 255)
let bitcoinRedHot = Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)

struct UsdBtcMatrixBackground: View {
    var animated: Bool = true
    var frozenTime: TimeInterval = 11.4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let live = animated && !reduceMotion
        ZStack {
            bitcoinVoid
            RadialGradient(
                colors: [
                    Color(red: 42 / 255, green: 11 / 255, blue: 12 / 255),
                    Color(red: 18 / 255, green: 8 / 255, blue: 10 / 255),
                    bitcoinVoid
                ],
                center: .topTrailing,
                startRadius: 0,
                endRadius: 520
            )
            if live {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
                    matrixCanvas(time: context.date.timeIntervalSinceReferenceDate, raining: true)
                }
            } else {
                matrixCanvas(time: frozenTime, raining: !animated)
            }
            scanlines
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var scanlines: some View {
        Canvas { context, size in
            var y: CGFloat = 0
            while y <= size.height {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(Color.white.opacity(0.045)), lineWidth: 1)
                y += 4
            }
        }
        .opacity(0.55)
        .allowsHitTesting(false)
    }

    private func matrixCanvas(time: TimeInterval, raining: Bool) -> some View {
        Canvas { context, size in
            drawGrid(context: context, size: size, time: time, drifting: raining)
            drawGlyphs(context: context, size: size, time: time, raining: raining)
        }
    }

    private func drawGrid(context: GraphicsContext, size: CGSize, time: TimeInterval, drifting: Bool) {
        let step: CGFloat = 28
        let drift = drifting ? CGFloat((time / 3.7).truncatingRemainder(dividingBy: 1)) * step : 0
        var grid = Path()
        var x = drift - step
        while x <= size.width + step {
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
            x += step
        }
        var y = drift - step
        while y <= size.height + step {
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
            y += step
        }
        context.stroke(grid, with: .color(bitcoinRed.opacity(0.22)), lineWidth: 1)
    }

    private func drawGlyphs(context: GraphicsContext, size: CGSize, time: TimeInterval, raining: Bool) {
        let pitch: CGFloat = size.width < 700 ? 22 : 28
        let fontSize: CGFloat = 15
        let columns = max(Int(ceil(size.width / pitch)), 1)
        let rows = max(Int(ceil(size.height / fontSize)) + 8, 8)
        let hex = ["0", "1", "0", "1", "A", "B", "C", "D", "E", "F"]

        for column in 0..<columns {
            let seed = matrixHash(column &* 19 &+ 5)
            let speed = 1.5 + seed * 2.6
            let trail = 12 + Int(matrixHash(column &* 31 &+ 9) * 10)
            let phase = matrixHash(column &* 43 &+ 2) * Double(rows + trail)
            let cycle = Double(rows + trail + 4)
            let head = raining
                ? (time * speed + phase).truncatingRemainder(dividingBy: cycle)
                : Double((column * 5) % rows)
            let tick = raining ? Int(head) : 0

            for trailIndex in 0..<trail {
                let row = Int(head) - trailIndex
                guard row >= 0, row < rows else { continue }
                let fade = 1 - (Double(trailIndex) / Double(trail))
                let opacity = raining
                    ? (trailIndex == 0 ? 0.42 : max(fade * 0.28, 0.06))
                    : 0.12
                let glyphHash = matrixHash(column &* 17 &+ row &* 13 &+ tick)
                let glyph = glyphHash < 0.84 ? "₿" : hex[Int(glyphHash * 97) % hex.count]
                let point = CGPoint(
                    x: CGFloat(column) * pitch + pitch * 0.5,
                    y: CGFloat(row) * fontSize
                )
                let resolved = context.resolve(
                    Text(glyph)
                        .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                        .foregroundColor((trailIndex == 0 && raining ? bitcoinRedHot : bitcoinRed).opacity(opacity))
                )
                context.draw(resolved, at: point, anchor: .top)
            }
        }
    }

    private func matrixHash(_ value: Int) -> Double {
        let mixed = sin(Double(value) * 12.9898) * 43758.5453
        return mixed - floor(mixed)
    }
}

struct UsdBtcHeroPanel: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        shape
            .fill(bitcoinPanel)
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            }
    }
}

enum UsdBtcBillStyle {
    static let palette: [Color] = [
        bitcoinOrange,
        Color(red: 0.22, green: 0.47, blue: 0.93),
        Color(red: 0.20, green: 0.62, blue: 0.38),
        Color(red: 0.76, green: 0.28, blue: 0.48),
        Color(red: 0.55, green: 0.36, blue: 0.96),
        Color(red: 0.18, green: 0.66, blue: 0.72),
        Color(red: 0.90, green: 0.72, blue: 0.18),
        Color(red: 0.42, green: 0.45, blue: 0.58)
    ]

    static func color(at index: Int) -> Color {
        palette[index % palette.count]
    }

    static func color(forName name: String, in names: [String]) -> Color {
        color(at: names.firstIndex(of: name) ?? 0)
    }
}

struct UsdBtcShareCard: View {
    let title: String
    let bills: [UsdBtcBillSeries]
    let monthsBack: Int
    var colorNames: [String] = []
    var quote: BillBtcBacktest.BitcoinQuote = BillBtcBacktest.randomBitcoinQuote()

    private var change: BillBtcBacktest.BitcoinSpendChange? {
        BillBtcBacktest.storyChange(bills: bills, monthsBack: monthsBack)
    }

    private var thenNow: BillBtcBacktest.ThenNowSnapshot? {
        BillBtcBacktest.thenNow(from: bills)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image("BrandMark")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                Text("BILLS & BALANCE")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .tracking(1.4)
                    .foregroundStyle(Color.white.opacity(0.72))
                Spacer(minLength: 8)
                Text("₿")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(bitcoinRedHot)
            }

            shareHeadline
                .padding(.top, 16)

            Rectangle()
                .fill(bitcoinRed)
                .frame(width: 42, height: 3)
                .padding(.top, 10)

            if let thenNow {
                UsdBtcThenNowComparison(
                    snapshot: thenNow,
                    style: .share
                )
                .padding(.top, 14)
            }

            UsdBtcComparisonChart(
                bills: bills,
                style: .share,
                colorNames: colorNames,
                showsKey: true,
                plotHeight: 118
            )
            .padding(.top, 14)

            Spacer(minLength: 10)

            VStack(spacing: 3) {
                Text(BillBtcBacktest.shareChartFooter())
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.5))
                Text(BillBtcBacktest.shareDisclaimer)
                    .font(.system(size: 8, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.36))
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        .padding(22)
        .frame(width: Self.canvasWidth, height: Self.canvasHeight, alignment: .topLeading)
        .background(UsdBtcMatrixBackground(animated: false))
    }

    @ViewBuilder
    private var shareHeadline: some View {
        if let change {
            let percent = BillBtcBacktest.percentPoints(change.percentLess)
            let noun = bills.count <= 1 ? "BILL" : "BILLS"
            let word = change.percentLess >= 0 ? "LESS BITCOIN" : "MORE BITCOIN"
            VStack(alignment: .leading, spacing: 2) {
                Text("// SAME \(noun)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(Color.white.opacity(0.6))
                Text("\(percent)%")
                    .font(.system(size: 64, weight: .bold, design: .default))
                    .foregroundStyle(Color.white)
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(word)
                    .font(.system(size: 20, weight: .bold, design: .default))
                    .tracking(-0.4)
                    .foregroundStyle(bitcoinRedHot)
            }
            .accessibilityLabel(BillBtcBacktest.storyHeadline(percentLess: change.percentLess, billCount: bills.count))
        } else {
            Text(BillBtcBacktest.sameDollarsCaption(billCount: bills.count))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
        }
    }

    static let canvasWidth: CGFloat = 400
    static let canvasHeight: CGFloat = 500

    static func pngImage(
        title: String,
        bills: [UsdBtcBillSeries],
        monthsBack: Int,
        colorNames: [String] = []
    ) -> UIImage? {
        let snapshotID = UUID()
        let quote = BillBtcBacktest.randomBitcoinQuote()
        let card = UsdBtcShareCard(
            title: title,
            bills: bills,
            monthsBack: monthsBack,
            colorNames: colorNames,
            quote: quote
        )
        let renderer = ImageRenderer(content: card.id(snapshotID))
        renderer.scale = 1080 / canvasWidth
        renderer.isOpaque = true
        renderer.proposedSize = ProposedViewSize(width: canvasWidth, height: canvasHeight)
        return renderer.uiImage
    }

    static func pngURL(
        title: String,
        bills: [UsdBtcBillSeries],
        monthsBack: Int,
        colorNames: [String] = []
    ) -> URL? {
        removeStaleSharePNGs()
        guard let image = pngImage(
            title: title,
            bills: bills,
            monthsBack: monthsBack,
            colorNames: colorNames
        ), let data = image.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitcoin-deflation-\(UUID().uuidString).png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func removeStaleSharePNGs() {
        let tmp = FileManager.default.temporaryDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in files {
            let name = url.lastPathComponent
            let isOldTitle = name.hasSuffix(".png") && name.contains("USD vs BTC")
            let isPriorExport = name.hasPrefix("bitcoin-deflation-") && name.hasSuffix(".png")
            if isOldTitle || isPriorExport {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

struct UsdBtcStoryHeadline: View {
    let change: BillBtcBacktest.BitcoinSpendChange?
    let billCount: Int
    var style: UsdBtcComparisonChart.Style = .inApp
    var onDark: Bool = false

    private var isShare: Bool { style == .share }
    private var dark: Bool { isShare || onDark }

    var body: some View {
        if let change {
            let percent = BillBtcBacktest.percentPoints(change.percentLess)
            let noun = billCount <= 1 ? "bill" : "bills"
            let word = change.percentLess >= 0 ? "less" : "more"
            let accent = change.percentLess >= 0 ? (dark ? bitcoinRedHot : Color(red: 0.76, green: 0.36, blue: 0.02)) : (dark ? Color.white : Color.primary)
            (
                Text("Same \(noun). ")
                    .foregroundStyle(dark ? Color.white : Color.primary)
                + Text("\(percent)%")
                    .foregroundStyle(accent)
                + Text(" \(word) Bitcoin.")
                    .foregroundStyle(dark ? Color.white : Color.primary)
            )
            .font(isShare
                  ? .system(size: 19, weight: .bold, design: .default)
                  : (dark
                     ? .system(.title2, design: .default, weight: .bold)
                     : .system(.title3, design: .rounded, weight: .bold)))
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(BillBtcBacktest.storyHeadline(percentLess: change.percentLess, billCount: billCount))
        } else {
            Text(BillBtcBacktest.sameDollarsCaption(billCount: billCount))
                .font(isShare
                      ? .system(size: 17, weight: .semibold, design: .rounded)
                      : .title3.weight(.semibold))
                .foregroundStyle(dark ? Color.white : Color.primary)
        }
    }
}

struct UsdBtcThenNowComparison: View {
    let snapshot: BillBtcBacktest.ThenNowSnapshot
    var style: UsdBtcComparisonChart.Style = .inApp
    var onDark: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var nowVisible = false

    private var isShare: Bool { style == .share }
    private var dark: Bool { isShare || onDark }

    private var muted: Color {
        dark ? Color.white.opacity(0.6) : Color.secondary
    }

    private var primary: Color {
        dark ? Color.white : Color.primary
    }

    private var highlightColor: Color {
        dark ? bitcoinRedHot : bitcoinOrange
    }

    private var usdLabel: String {
        "\(BillBtcBacktest.compactUsd((snapshot.monthlyUsd as NSDecimalNumber).doubleValue))/mo avg"
    }

    var body: some View {
        Group {
            if dark {
                siteComparison
            } else {
                HStack(alignment: .center, spacing: 12) {
                    column(
                        eyebrow: "Then",
                        detail: "\(snapshot.thenLabel)  ·  \(usdLabel)",
                        sats: snapshot.thenSats,
                        highlight: false
                    )
                    Rectangle()
                        .fill(muted.opacity(0.7))
                        .frame(width: 20, height: 1)
                        .accessibilityHidden(true)
                    column(
                        eyebrow: "Now",
                        detail: usdLabel,
                        sats: snapshot.nowSats,
                        highlight: true
                    )
                    .opacity(reduceMotion || nowVisible ? 1 : 0)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .onAppear(perform: revealNow)
    }

    private var siteComparison: some View {
        HStack(alignment: .top, spacing: 0) {
            siteColumn(
                eyebrow: snapshot.thenLabel,
                amount: amountLabel(snapshot.thenSats),
                detail: usdLabel,
                highlight: false
            )
            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1)
                .padding(.vertical, 4)
            siteColumn(
                eyebrow: "Today",
                amount: amountLabel(snapshot.nowSats),
                detail: usdLabel,
                highlight: true
            )
            .opacity(isShare || reduceMotion || nowVisible ? 1 : 0)
        }
    }

    private func siteColumn(eyebrow: String, amount: String, detail: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(eyebrow.uppercased())
                .font(.system(size: isShare ? 10 : 11, weight: .medium, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(muted)
            Text(amount)
                .font(.system(size: isShare ? 20 : 22, weight: .semibold, design: .monospaced))
                .foregroundStyle(highlight ? highlightColor : primary)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(detail)
                .font(.system(size: isShare ? 11 : 12, weight: .medium, design: .monospaced))
                .foregroundStyle(muted)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, isShare ? 0 : 2)
    }

    private func amountLabel(_ sats: Double) -> String {
        isShare ? BillBtcBacktest.bitcoinCaption(fromSats: sats) : BillBtcBacktest.satsCaption(sats)
    }

    private var accessibilityText: String {
        let then = amountLabel(snapshot.thenSats)
        let now = amountLabel(snapshot.nowSats)
        return "\(snapshot.thenLabel) \(then). Now \(now). Same \(usdLabel)."
    }

    private func column(eyebrow: String, detail: String, sats: Double, highlight: Bool) -> some View {
        VStack(alignment: highlight ? .trailing : .leading, spacing: isShare ? 3 : 4) {
            Text(eyebrow.uppercased())
                .font(.system(size: isShare ? 10 : 11, weight: .semibold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(highlight ? bitcoinOrange.opacity(0.85) : muted)
            Text(amountLabel(sats))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(highlight ? bitcoinOrange : primary)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(detail)
                .font(.system(size: isShare ? 11 : 12, weight: .medium, design: .rounded))
                .foregroundStyle(muted)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: highlight ? .trailing : .leading)
    }

    private func revealNow() {
        guard !isShare, !reduceMotion else {
            nowVisible = true
            return
        }
        nowVisible = false
        withAnimation(.easeOut(duration: 0.55).delay(0.08)) {
            nowVisible = true
        }
    }
}

struct UsdBtcComparisonChart: View {
    enum Style {
        case share
        case inApp
        case compact
    }

    let bills: [UsdBtcBillSeries]
    var style: Style = .share
    var colorNames: [String] = []
    var showsKey: Bool = true
    var plotHeight: CGFloat? = nil
    var onReorder: (([String]) -> Void)? = nil
    var onDark: Bool = false

    @State private var draggingName: String?

    private var isCompact: Bool { style == .compact }

    private var dark: Bool { style == .share || onDark }

    private var accent: Color {
        dark ? bitcoinRedHot : bitcoinOrange
    }

    private var gridColor: Color {
        dark ? Color.white.opacity(0.12) : Color.primary.opacity(0.09)
    }

    private var labelColor: Color {
        dark ? Color.white.opacity(0.68) : Color.secondary
    }

    private var resolvedPlotHeight: CGFloat {
        if let plotHeight { return plotHeight }
        switch style {
        case .share: return 140
        case .compact: return 72
        case .inApp: return 188
        }
    }

    private var plottedBill: UsdBtcBillSeries {
        BillBtcBacktest.combinedBillSeries(from: bills)
    }

    private var backtestLabel: String {
        BillBtcBacktest.backtestCaption(
            monthCount: BillBtcBacktest.backtestMonthSpan(from: plottedBill.months.map(\.month))
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style == .share ? 10 : (isCompact ? 0 : 14)) {
            if !isCompact {
                HStack(alignment: .firstTextBaseline) {
                    Text(style == .share ? "Bitcoin needed" : "Sats needed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(labelColor)
                    Spacer(minLength: 8)
                    Text(backtestLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(labelColor)
                        .lineLimit(1)
                }
            }
            chartCanvas
                .frame(maxWidth: .infinity)
                .frame(height: resolvedPlotHeight)
            if showsKey {
                chartKey
            }
        }
    }

    private var keyItems: [BillBtcBacktest.ChartKeyItem] {
        BillBtcBacktest.chartKeyItems(from: bills)
    }

    private var canReorder: Bool {
        style == .inApp && onReorder != nil && keyItems.count > 1
    }

    private var chartKey: some View {
        let items = keyItems
        let visibleItems = style == .share ? Array(items.prefix(3)) : items
        let overflow = items.count - visibleItems.count
        return Group {
            if !items.isEmpty {
                let rows = VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider().opacity(dark ? 0.18 : 1)
                        }
                        keyRow(item)
                            .opacity(draggingName == item.name ? 0.55 : 1)
                            .modifier(UsdBtcKeyReorderModifier(
                                enabled: canReorder,
                                name: item.name,
                                items: items.map(\.name),
                                draggingName: $draggingName,
                                onReorder: onReorder
                            ))
                    }
                    if overflow > 0 {
                        Text("+\(overflow) more")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(labelColor)
                            .padding(.top, 6)
                    }
                    if canReorder {
                        Text("Hold a row to reorder")
                            .font(.caption2)
                            .foregroundStyle(labelColor)
                            .padding(.top, 8)
                    }
                }
                if style == .inApp, items.count > 4 {
                    ScrollView {
                        rows
                    }
                    .frame(maxHeight: 240)
                    .scrollIndicators(.visible)
                } else {
                    rows
                }
            }
        }
    }

    private func keyRow(_ item: BillBtcBacktest.ChartKeyItem) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accent, accent.opacity(0.65)],
                        startPoint: .bottom,
                        endPoint: .top
                    )
                )
                .frame(width: 4, height: style == .share ? 22 : 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: style == .share ? 13 : 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(nameColor)
                    .lineLimit(1)
                Text("\(BillBtcBacktest.compactUsd((item.monthlyUsd as NSDecimalNumber).doubleValue))/mo avg · \(BillBtcBacktest.actualDataCaption(actualMonths: item.actualMonths))")
                    .font(.system(size: style == .share ? 10 : 11, weight: .medium, design: .rounded))
                    .foregroundStyle(amountColor)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            Text(BillBtcBacktest.signedPercentLabel(
                BillBtcBacktest.BitcoinSpendChange(
                    percentLess: item.percentLess,
                    years: 1,
                    monthCount: 1
                )
            ))
            .font(.system(size: style == .share ? 13 : 15, weight: .semibold, design: .rounded))
            .foregroundStyle(item.percentLess >= 0 ? Color.green : Color.red.opacity(0.85))
            .monospacedDigit()
            .frame(minWidth: 44, alignment: .trailing)
        }
        .padding(.vertical, style == .share ? 4 : 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var amountColor: Color {
        dark ? Color.white.opacity(0.65) : Color.secondary
    }

    private var nameColor: Color {
        dark ? Color.white.opacity(0.95) : Color.primary
    }

    private var chartCanvas: some View {
        Canvas { context, size in
            let datesAxis = Array(Set(plottedBill.months.map(\.month))).sorted()
            guard let line = BillBtcBacktest.indexedAverageLine(from: plottedBill.months),
                  datesAxis.count > 1 else { return }

            let values = line.sats
            let maxV = BillBtcBacktest.plotMax(values)
            let minV = 0.0
            let span = max(maxV - minV, 1)
            let leading: CGFloat = 6
            let trailing: CGFloat = isCompact ? 7 : 44
            let top: CGFloat = isCompact ? 6 : 8
            let bottom: CGFloat = isCompact ? 16 : 22
            let plot = CGRect(
                x: leading,
                y: top,
                width: size.width - leading - trailing,
                height: size.height - top - bottom
            )

            func xPosition(for date: Date) -> CGFloat {
                guard let index = datesAxis.firstIndex(of: date) else { return plot.minX }
                return plot.minX + plot.width * CGFloat(index) / CGFloat(max(datesAxis.count - 1, 1))
            }

            func point(date: Date, value: Double) -> CGPoint {
                CGPoint(
                    x: xPosition(for: date),
                    y: plot.maxY - plot.height * CGFloat((value - minV) / span)
                )
            }

            if isCompact {
                var baseline = Path()
                baseline.move(to: CGPoint(x: plot.minX, y: plot.maxY))
                baseline.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                context.stroke(baseline, with: .color(gridColor.opacity(0.55)), lineWidth: 1)
            } else {
                var grid = Path()
                let gridSteps = 4
                for step in 0...gridSteps {
                    let y = plot.maxY - plot.height * CGFloat(step) / CGFloat(gridSteps)
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                }
                context.stroke(grid, with: .color(gridColor), lineWidth: 0.5)
            }

            let points = zip(line.dates, values).map { point(date: $0, value: $1) }
            var area = Path()
            if let first = points.first, let last = points.last {
                area.move(to: CGPoint(x: first.x, y: plot.maxY))
                area.addLine(to: first)
                for p in points.dropFirst() { area.addLine(to: p) }
                area.addLine(to: CGPoint(x: last.x, y: plot.maxY))
                area.closeSubpath()
                context.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [
                            accent.opacity(dark ? 0.42 : 0.28),
                            accent.opacity(0.02)
                        ]),
                        startPoint: CGPoint(x: plot.midX, y: points.map(\.y).min() ?? plot.minY),
                        endPoint: CGPoint(x: plot.midX, y: plot.maxY)
                    )
                )
            }

            var path = Path()
            if let first = points.first {
                path.move(to: first)
                for p in points.dropFirst() { path.addLine(to: p) }
            }
            context.stroke(
                path,
                with: .linearGradient(
                    Gradient(colors: [
                        accent,
                        dark ? bitcoinRed : Color(red: 0.93, green: 0.46, blue: 0.04)
                    ]),
                    startPoint: CGPoint(x: plot.minX, y: plot.midY),
                    endPoint: CGPoint(x: plot.maxX, y: plot.midY)
                ),
                style: StrokeStyle(lineWidth: isCompact ? 2.2 : 2.8, lineCap: .round, lineJoin: .round)
            )

            if let first = points.first {
                let dot = Path(ellipseIn: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6))
                context.fill(dot, with: .color(accent))
            }
            if let last = points.last {
                let halo = Path(ellipseIn: CGRect(x: last.x - 7, y: last.y - 7, width: 14, height: 14))
                context.fill(halo, with: .color(accent.opacity(dark ? 0.24 : 0.16)))
                let dot = Path(ellipseIn: CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7))
                context.fill(dot, with: .color(accent))
                context.stroke(dot, with: .color(Color.white.opacity(0.9)), lineWidth: 1)
            }

            if !isCompact {
                let gridSteps = 4
                for step in 0...gridSteps {
                    let value = minV + (maxV - minV) * Double(step) / Double(gridSteps)
                    let y = plot.maxY - plot.height * CGFloat(step) / CGFloat(gridSteps)
                    let resolved = context.resolve(
                        Text(style == .share ? BillBtcBacktest.compactBitcoinAxis(value) : BillBtcBacktest.compactSats(value))
                            .font(.caption2)
                            .foregroundColor(labelColor)
                    )
                    context.draw(resolved, at: CGPoint(x: size.width - 4, y: y), anchor: .trailing)
                }
            }

            let labels = yearLabels(from: datesAxis)
            for (xRatio, text) in labels {
                let resolved = context.resolve(
                    Text(text)
                        .font(.system(size: isCompact ? 9 : 10, weight: .medium, design: .rounded))
                        .foregroundColor(labelColor)
                )
                let x = plot.minX + plot.width * xRatio
                let anchor: UnitPoint = xRatio == 0 ? .bottomLeading : (xRatio == 1 ? .bottomTrailing : .bottom)
                context.draw(resolved, at: CGPoint(x: x, y: size.height - 6), anchor: anchor)
            }
        }
        .accessibilityLabel(style == .share ? "Backtest of Bitcoin needed over time" : "Backtest of sats needed over time")
    }

    private func yearLabels(from dates: [Date]) -> [(CGFloat, String)] {
        guard let first = dates.first, let last = dates.last else { return [] }
        let cal = Calendar.current
        let startYear = cal.component(.year, from: first)
        let endYear = cal.component(.year, from: last)
        if startYear == endYear {
            return [(0, String(startYear))]
        }
        if !isCompact, endYear - startYear >= 3 {
            let mid = startYear + (endYear - startYear) / 2
            return [(0, String(startYear)), (0.5, String(mid)), (1, String(endYear))]
        }
        return [(0, String(startYear)), (1, String(endYear))]
    }
}

private struct UsdBtcKeyReorderModifier: ViewModifier {
    let enabled: Bool
    let name: String
    let items: [String]
    @Binding var draggingName: String?
    var onReorder: (([String]) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrag {
                    draggingName = name
                    return NSItemProvider(object: name as NSString)
                }
                .onDrop(
                    of: [UTType.plainText],
                    delegate: UsdBtcKeyDropDelegate(
                        name: name,
                        items: items,
                        draggingName: $draggingName,
                        onReorder: onReorder
                    )
                )
        } else {
            content
        }
    }
}

private struct UsdBtcKeyDropDelegate: DropDelegate {
    let name: String
    let items: [String]
    @Binding var draggingName: String?
    var onReorder: (([String]) -> Void)?

    func dropEntered(info: DropInfo) {
        guard let draggingName, draggingName != name,
              let from = items.firstIndex(of: draggingName),
              let to = items.firstIndex(of: name),
              from != to else { return }
        var next = items
        next.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        onReorder?(next)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingName = nil
        return true
    }
}

struct UsdBtcActivityCard: View {
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    let onOpen: () -> Void

    private var report: UsdBtcReportData? {
        guard let full = reportsViewModel.usdBtcReport else { return nil }
        return BillBtcBacktest.windowed(
            reportsViewModel.filteredUsdBtcReport(full),
            monthsBack: reportsViewModel.usdBtcMonthsBack
        )
    }

    private var previewBills: [UsdBtcBillSeries] {
        guard let report else { return [] }
        return [BillBtcBacktest.combinedMonthlySeries(from: report)]
    }

    private var legendNames: [String] {
        guard let report else { return [] }
        return reportsViewModel.orderedUsdBtcNames(report.bills.map(\.name))
    }

    private var billCount: Int { report?.bills.count ?? 0 }

    private var change: BillBtcBacktest.BitcoinSpendChange? {
        guard let report else { return nil }
        return BillBtcBacktest.storyChange(from: report)
    }

    private var averages: BillBtcBacktest.MonthlyAverages? {
        guard let report else { return nil }
        return BillBtcBacktest.storyAverages(from: report)
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                UsdBtcStoryHeadline(change: change, billCount: billCount, style: .inApp)
                if let averages {
                    Text("\(BillBtcBacktest.compactUsd((averages.monthlyUsd as NSDecimalNumber).doubleValue))/mo avg")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if !previewBills.isEmpty {
                    UsdBtcComparisonChart(
                        bills: previewBills,
                        style: .compact,
                        colorNames: legendNames,
                        showsKey: false,
                        plotHeight: 64
                    )
                }
                HStack(alignment: .center, spacing: 8) {
                    billLegend
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardCardBackground())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Bitcoin Deflation")
        .accessibilityHint("Opens Bitcoin Deflation")
    }

    private var billLegend: some View {
        let names = legendNames
        let visible = Array(names.prefix(4))
        return HStack(spacing: 10) {
            ForEach(visible, id: \.self) { name in
                HStack(spacing: 5) {
                    Circle()
                        .fill(bitcoinOrange)
                        .frame(width: 6, height: 6)
                    Text(name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if names.count > 4 {
                Text("+\(names.count - 4)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(names.isEmpty ? "Bitcoin bills" : names.joined(separator: ", "))
    }
}
