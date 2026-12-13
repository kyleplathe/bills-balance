import XCTest
@testable import BillsAndBalance

final class BitcoinDeflationTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func candidate(
        _ year: Int, _ month: Int, _ day: Int,
        title: String,
        usd: Decimal,
        btc: Decimal? = nil,
        price: Decimal? = nil,
        billName: String? = nil,
        category: String? = nil,
        source: String? = nil,
        kind: String? = LedgerKind.spend
    ) -> BillBtcBacktest.LedgerCandidate {
        BillBtcBacktest.LedgerCandidate(
            date: date(year, month, day),
            title: title,
            usd: usd,
            btc: btc,
            price: price,
            billName: billName,
            billSeriesId: nil,
            category: category,
            source: source,
            kind: kind
        )
    }

    func testMonthAmountPrefersStoredPriceOverHistorical() {
        let due = date(2026, 11, 2)
        let storedPrice: Decimal = 76_224
        let paid = Decimal(string: "787.67")! / storedPrice
        let actual = candidate(
            2026, 11, 2,
            title: "Mortgage",
            usd: Decimal(string: "787.67")!,
            btc: paid,
            price: storedPrice,
            billName: "Mortgage",
            category: "Housing",
            source: "csv"
        )
        let result = BillBtcBacktest.monthAmount(
            template: BillBtcBacktest.Template(name: "Mortgage", amount: Decimal(string: "787.67")!, dueDay: 2, seriesId: nil, category: "Housing"),
            dueDate: due,
            actual: actual,
            historicalPrice: 118_000,
            currentPrice: 118_000,
            now: date(2026, 12, 13),
            calendar: calendar
        )
        XCTAssertEqual(result?.price, storedPrice)
        XCTAssertEqual(result?.btc, paid)
        XCTAssertEqual(result?.isEstimate, false)
    }

    func testTransfersAreExcludedFromCandidates() {
        let mortgage = candidate(
            2026, 11, 2,
            title: "Mortgage",
            usd: 750,
            btc: Decimal(string: "0.01"),
            price: 75_000,
            billName: "Mortgage",
            category: "Housing",
            kind: LedgerKind.transfer
        )
        let spend = candidate(
            2026, 11, 3,
            title: "Mortgage",
            usd: 750,
            btc: Decimal(string: "0.01"),
            price: 75_000,
            billName: "Mortgage",
            category: "Housing"
        )
        XCTAssertFalse(BillBtcBacktest.isUsdBtcBillPayment(kind: LedgerKind.transfer, isCredit: false))
        XCTAssertFalse(BillBtcBacktest.isUsdBtcBillPayment(kind: LedgerKind.spend, isCredit: true))
        XCTAssertTrue(BillBtcBacktest.isUsdBtcBillPayment(kind: LedgerKind.spend, isCredit: false))
        XCTAssertEqual(BillBtcBacktest.paymentCandidates([mortgage, spend]).map(\.title), ["Mortgage"])
        XCTAssertEqual(BillBtcBacktest.paymentCandidates([mortgage, spend]).map(\.source), [nil])
        let template = BillBtcBacktest.Template(name: "Mortgage", amount: 750, dueDay: 2, seriesId: nil, category: "Housing")
        XCTAssertTrue(BillBtcBacktest.bitcoinPaidTemplates(from: [template], candidates: [mortgage]).isEmpty)
        XCTAssertEqual(
            BillBtcBacktest.bitcoinPaidTemplates(from: [template], candidates: [mortgage, spend]).map(\.name),
            ["Mortgage"]
        )
    }

    func testUniqueAmountWithoutNameMatchIsNotBitcoinPaid() {
        let cursor = BillBtcBacktest.Template(name: "Cursor", amount: 60, dueDay: 12, seriesId: nil, category: "Business")
        let rows = [
            candidate(2026, 6, 4, title: "APPLECARD GSBANK", usd: 60, btc: Decimal(string: "0.0008"), price: 75_000, category: "Shopping"),
            candidate(2026, 6, 4, title: "Transfer to Strike Business", usd: 60, btc: Decimal(string: "0.0008"), price: 75_000, category: "Transfer", kind: LedgerKind.transfer)
        ]
        XCTAssertTrue(BillBtcBacktest.bitcoinPaidTemplates(from: [cursor], candidates: rows).isEmpty)
    }

    func testTrackedBitcoinBillIsIncludedEvenWhenAmountIsUnique() {
        let mortgage = BillBtcBacktest.Template(
            name: "Mortgage", amount: Decimal(string: "787.67")!, dueDay: 3, seriesId: nil, category: "Housing", trackInBitcoin: true
        )
        let cursor = BillBtcBacktest.Template(name: "Cursor", amount: 60, dueDay: 12, seriesId: nil, category: "Business")
        let rows = [
            candidate(2026, 10, 2, title: "Mortgage", usd: Decimal(string: "787.67")!, btc: Decimal(string: "0.0093"), price: 85_000, billName: "Mortgage", category: "Housing"),
            candidate(2026, 6, 4, title: "APPLECARD GSBANK", usd: 60, btc: Decimal(string: "0.0008"), price: 75_000, category: "Shopping"),
            candidate(2026, 6, 4, title: "Transfer to Strike Business", usd: 60, btc: Decimal(string: "0.0008"), price: 75_000, kind: LedgerKind.transfer)
        ]
        XCTAssertEqual(
            BillBtcBacktest.bitcoinPaidTemplates(from: [mortgage, cursor], candidates: rows).map(\.name),
            ["Mortgage"]
        )
    }

    func testCurrentMonthWithoutPaymentIsOmitted() {
        let now = date(2026, 12, 13)
        let december = date(2026, 12, 1)
        let november = date(2026, 11, 1)
        XCTAssertFalse(BillBtcBacktest.shouldIncludeUsdBtcMonth(
            monthStart: december, now: now, hasActualPayment: false, historicalPrice: 90_000, calendar: calendar
        ))
        XCTAssertTrue(BillBtcBacktest.shouldIncludeUsdBtcMonth(
            monthStart: december, now: now, hasActualPayment: true, historicalPrice: nil, calendar: calendar
        ))
        XCTAssertFalse(BillBtcBacktest.shouldIncludeUsdBtcMonth(
            monthStart: november, now: now, hasActualPayment: false, historicalPrice: nil, calendar: calendar
        ))
        XCTAssertTrue(BillBtcBacktest.shouldIncludeUsdBtcMonth(
            monthStart: november, now: now, hasActualPayment: false, historicalPrice: 90_000, calendar: calendar
        ))
    }

    func testHeadlineMatchesSmoothedChartLine() {
        let start = date(2024, 1, 1)
        let months: [UsdBtcMonthPoint] = (0..<24).map { index in
            let amount: Decimal = index == 23
                ? Decimal(string: "0.001")!
                : Decimal(string: "0.020")! - Decimal(index) * Decimal(string: "0.0005")!
            return UsdBtcMonthPoint(
                month: calendar.date(byAdding: .month, value: index, to: start)!,
                usdExpenses: 100,
                btcAtTime: amount,
                btcValueNow: 100,
                btcAmount: amount,
                avgBtcPrice: 1,
                isEstimate: false
            )
        }
        let bill = UsdBtcBillSeries(name: "Mortgage", months: months, totalUsd: 100, totalBtcAtTime: 1, totalBtcValueNow: 100)
        let report = UsdBtcReportData(
            months: months,
            bills: [bill],
            totalUsd: 100,
            totalBtcAtTime: 1,
            totalBtcValueNow: 100,
            monthsBack: months.count,
            trackedBillNames: ["Mortgage"],
            estimatedMonths: 0,
            actualMonths: months.count
        )
        let headline = BillBtcBacktest.storyChange(from: report)
        let chart = BillBtcBacktest.chartKeyItems(from: [bill]).first
        XCTAssertEqual(
            (headline?.percentLess as NSDecimalNumber?)?.doubleValue ?? -1,
            (chart?.percentLess as NSDecimalNumber?)?.doubleValue ?? -2,
            accuracy: 0.000_000_1
        )
        let rawFirst = (months.first!.btcAmount as NSDecimalNumber).doubleValue
        let rawLast = (months.last!.btcAmount as NSDecimalNumber).doubleValue
        let rawPercent = (rawFirst - rawLast) / rawFirst
        XCTAssertNotEqual(rawPercent, (headline?.percentLess as NSDecimalNumber?)?.doubleValue ?? rawPercent, accuracy: 0.05)
    }

    func testNovemberPrefersEarlierNonManualMortgage() {
        let template = BillBtcBacktest.Template(name: "Mortgage", amount: Decimal(string: "787.67")!, dueDay: 3, seriesId: nil, category: "Housing")
        let rows = [
            candidate(2026, 11, 25, title: "Mortgage", usd: Decimal(string: "787.67")!, btc: Decimal(string: "0.013142728425549")!, price: 59_932, billName: "Mortgage", category: "Housing", source: "manual"),
            candidate(2026, 11, 2, title: "Mortgage", usd: Decimal(string: "787.67")!, btc: Decimal(string: "0.01042627")!, price: Decimal(string: "76224.77")!, billName: "Mortgage", category: "Housing", source: "csv")
        ]
        let index = BillBtcBacktest.matchingIndex(
            template: template,
            in: rows,
            used: [],
            monthStart: date(2026, 11, 1),
            monthEnd: date(2026, 12, 1),
            calendar: calendar
        )
        XCTAssertEqual(index, 1)
        XCTAssertEqual(rows[index!].source, "csv")
    }

    func testMortgageActualsMatchStoredSatsAndSkipEmptyDecember() {
        let template = BillBtcBacktest.Template(
            name: "Mortgage", amount: Decimal(string: "787.67")!, dueDay: 3, seriesId: nil, category: "Housing", trackInBitcoin: true
        )
        let rows: [BillBtcBacktest.LedgerCandidate] = mortgageRows()
        let now = date(2026, 12, 13)
        var sats: [Double] = []
        var month = date(2025, 1, 1)
        while month <= date(2026, 12, 1) {
            let monthEnd = calendar.date(byAdding: .month, value: 1, to: month)!
            let index = BillBtcBacktest.matchingIndex(
                template: template,
                in: rows,
                used: [],
                monthStart: month,
                monthEnd: monthEnd,
                calendar: calendar
            )
            let actual = index.map { rows[$0] }
            let included = BillBtcBacktest.shouldIncludeUsdBtcMonth(
                monthStart: month,
                now: now,
                hasActualPayment: actual != nil,
                historicalPrice: nil,
                calendar: calendar
            )
            if calendar.component(.month, from: month) == 12 && calendar.component(.year, from: month) == 2026 {
                XCTAssertNil(actual)
                XCTAssertFalse(included)
            } else if included, let actual {
                let amount = BillBtcBacktest.monthAmount(
                    template: template,
                    dueDate: actual.date,
                    actual: actual,
                    historicalPrice: 118_000,
                    currentPrice: 118_000,
                    now: now,
                    calendar: calendar
                )
                XCTAssertEqual(amount?.price, actual.price)
                sats.append(BillBtcBacktest.satsValue(fromBTC: amount?.btc ?? 0))
            }
            month = monthEnd
        }
        let expected: [Double] = [
            786_000, 763_000, 901_000, 896_000, 783_000, 719_000, 711_000, 663_000, 682_000, 670_000, 761_000, 914_000,
            861_000, 1_010_000, 1_170_000, 1_190_000, 990_000, 1_130_000, 1_310_000, 1_250_000, 1_030_000, 930_000, 1_040_000
        ]
        XCTAssertEqual(sats.count, expected.count)
        for (got, want) in zip(sats, expected) {
            XCTAssertEqual(got, want, accuracy: 8_000)
        }
        XCTAssertEqual(
            BillBtcBacktest.bitcoinPaidTemplates(
                from: [
                    template,
                    BillBtcBacktest.Template(name: "HOA Dues", amount: Decimal(string: "467.14")!, dueDay: 3, seriesId: nil, category: "Housing", trackInBitcoin: true),
                    BillBtcBacktest.Template(name: "Xcel Energy", amount: Decimal(string: "50.5")!, dueDay: 15, seriesId: nil, category: "Utilities", trackInBitcoin: true),
                    BillBtcBacktest.Template(name: "Cursor", amount: 60, dueDay: 12, seriesId: nil, category: "Business")
                ],
                candidates: rows + [
                    candidate(2026, 8, 3, title: "HOA Dues", usd: Decimal(string: "467.14")!, btc: Decimal(string: "0.004")!, price: 60_000, billName: "HOA Dues", category: "Housing"),
                    candidate(2026, 8, 12, title: "Xcel Energy", usd: Decimal(string: "50.5")!, btc: Decimal(string: "0.0008")!, price: 60_000, billName: "Xcel Energy", category: "Utilities"),
                    candidate(2026, 6, 4, title: "APPLECARD GSBANK", usd: 60, btc: Decimal(string: "0.0008")!, price: 75_000),
                    candidate(2026, 6, 4, title: "Transfer to Strike Business", usd: 60, btc: Decimal(string: "0.0008")!, price: 75_000, kind: LedgerKind.transfer)
                ]
            ).map(\.name),
            ["HOA Dues", "Mortgage", "Xcel Energy"]
        )
    }

    func testCoinbaseChunksStayWithin300Candles() {
        let start = CoinbaseExchangeClient.historyFloor
        let end = date(2026, 12, 13)
        let ranges = CoinbaseExchangeClient.dailyChunkRanges(from: start, to: end, calendar: calendar)
        XCTAssertFalse(ranges.isEmpty)
        XCTAssertEqual(ranges.first?.start, start)
        XCTAssertEqual(ranges.last?.end, end)
        var covered = start
        for range in ranges {
            XCTAssertEqual(range.start, covered)
            let span = calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0
            XCTAssertLessThanOrEqual(span + 1, CoinbaseExchangeClient.maxCandles)
            covered = calendar.date(byAdding: .day, value: 1, to: range.end)!
        }
        let sample = Data("""
        [[1704326400,42650,44800,42860.58,44193.29,18193.8],[1704067200,42175.65,44240.8,42288.58,44220.78,7977.7]]
        """.utf8)
        let candles = try! CoinbaseExchangeClient.parseDailyCloses(from: sample)
        XCTAssertEqual(candles.count, 2)
        XCTAssertEqual((candles[0].1 as NSDecimalNumber).doubleValue, 44_193.29, accuracy: 0.01)
    }

    private func mortgageRows() -> [BillBtcBacktest.LedgerCandidate] {
        let raw: [(Int, Int, Int, String, String, String, String)] = [
            (2025, 1, 3, "750.34", "0.007859100000000001", "96233.67", "manual"),
            (2025, 2, 4, "750.34", "0.00762875", "99139.44", "manual"),
            (2025, 3, 4, "750.34", "0.00900808", "83959.07", "manual"),
            (2025, 4, 2, "750.34", "0.0089607", "84403", "manual"),
            (2025, 5, 2, "750.34", "0.00782982", "96593.54", "manual"),
            (2025, 6, 3, "750.34", "0.00719097", "105174.96", "manual"),
            (2025, 7, 2, "750.34", "0.00710827", "106398.6", "manual"),
            (2025, 8, 4, "750.34", "0.00662705", "114124.69", "manual"),
            (2025, 9, 3, "750.34", "0.00682184", "110865.98", "manual"),
            (2025, 10, 2, "787.67", "0.00670308", "118444.06", "manual"),
            (2025, 11, 4, "787.67", "0.00760601", "104383.24", "manual"),
            (2025, 12, 2, "787.67", "0.00913741", "86888.95", "manual"),
            (2026, 1, 5, "787.67", "0.00860728", "92240.52", "manual"),
            (2026, 2, 3, "782.53", "0.01007615", "78279.9", "manual"),
            (2026, 3, 3, "787.67", "0.01169708", "67875.06", "manual"),
            (2026, 4, 2, "787.67", "0.01194674", "66537.51", "manual"),
            (2026, 5, 4, "787.67", "0.00988188", "80424.21", "manual"),
            (2026, 6, 2, "787.67", "0.01125004", "70639.1", "manual"),
            (2026, 7, 2, "787.67", "0.01312274", "60562.05", "manual"),
            (2026, 8, 11, "787.67", "0.0124919", "63620.43", "csv"),
            (2026, 9, 1, "794.74", "0.0102538", "77506.88", "manual"),
            (2026, 10, 2, "787.67", "0.00931274", "85357.52", "manual"),
            (2026, 11, 2, "787.67", "0.01042627", "76224.77", "csv"),
            (2026, 11, 25, "787.67", "0.013142728425549", "59932", "manual")
        ]
        return raw.map { year, month, day, usd, btc, price, source in
            candidate(
                year, month, day,
                title: "Mortgage",
                usd: Decimal(string: usd)!,
                btc: Decimal(string: btc)!,
                price: Decimal(string: price)!,
                billName: "Mortgage",
                category: "Housing",
                source: source
            )
        }
    }
}
