import XCTest
import CoreData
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

@MainActor
final class UsdBtcReportLoadTests: XCTestCase {
    private var persistence: PersistenceController!
    private var viewModel: ReportsViewModel?
    private var restorePrices: (() -> Void)?

    override func setUp() async throws {
        persistence = PersistenceController(inMemory: true)
        restorePrices = BitcoinPriceService.shared.isolateHistoricalCacheForTesting()
    }

    override func tearDown() async throws {
        viewModel = nil
        restorePrices?()
        restorePrices = nil
        persistence = nil
    }

    func testLoadUsdBtcReportIncludesFlaggedBillsWithEmptyPriceCache() async throws {
        let context = persistence.container.viewContext
        let wallet = Account(context: context)
        wallet.id = UUID()
        wallet.name = "Strike"
        wallet.type = "digital wallet"
        wallet.currencyCode = "BTC"
        wallet.isHiddenFlag = false
        wallet.createdAt = Date()
        wallet.updatedAt = Date()

        let bills = [
            makeBill(name: "Mortgage", amount: "787.67", due: date(2027, 1, 1), category: "Housing", account: wallet),
            makeBill(name: "HOA Dues", amount: "467.14", due: date(2027, 1, 1), category: "Housing", account: wallet),
            makeBill(name: "Xcel Energy", amount: "50.5", due: date(2027, 1, 18), category: "Utilities", account: wallet)
        ]
        let billsByName = Dictionary(uniqueKeysWithValues: bills.map { ($0.name ?? "", $0) })
        for row in Self.realSpendRows {
            let entry = LedgerEntry(context: context)
            entry.id = UUID()
            entry.title = row.title
            entry.date = date(row.year, row.month, row.day)
            entry.account = wallet
            entry.category = row.category
            entry.isCredit = false
            entry.storedKind = LedgerKind.spend
            entry.sourceValue = row.source
            entry.usdAmount = NSDecimalNumber(decimal: Decimal(string: row.usd)!)
            entry.btcAmount = NSDecimalNumber(decimal: Decimal(string: row.btc)!)
            entry.btcPriceAtTransaction = NSDecimalNumber(decimal: Decimal(string: row.price)!)
            entry.createdAt = Date()
            entry.updatedAt = Date()
            if row.linked {
                entry.bill = billsByName[row.bill]
            }
        }
        XCTAssertEqual(BitcoinPriceService.shared.cachedHistoricalDayCount, 0)

        viewModel = ReportsViewModel(context: context, bitcoinPriceService: BitcoinPriceService.shared)
        await viewModel?.loadUsdBtcReport()

        let report = try XCTUnwrap(viewModel?.usdBtcReport)
        XCTAssertEqual(Set(report.bills.map(\.name)), ["HOA Dues", "Mortgage", "Xcel Energy"])

        let now = Date()
        let december = date(2026, 12, 1)
        let lookbackStart = calendar.date(byAdding: .month, value: -BillBtcBacktest.maxSliderLookbackMonths, to: now)!
        if december >= lookbackStart && december <= now {
            let xcel = try XCTUnwrap(report.bills.first { $0.name == "Xcel Energy" })
            XCTAssertTrue(xcel.months.contains { point in
                calendar.isDate(point.month, equalTo: december, toGranularity: .month) && !point.isEstimate
            })
        }
    }

    private var calendar: Calendar { Calendar.current }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func makeBill(name: String, amount: String, due: Date, category: String, account: Account) -> Bill {
        let bill = Bill(context: persistence.container.viewContext)
        bill.id = UUID()
        bill.name = name
        bill.amount = NSDecimalNumber(decimal: Decimal(string: amount)!)
        bill.dueDate = due
        bill.category = category
        bill.trackInBitcoinFlag = true
        bill.recurrenceType = "monthly"
        bill.recurrenceInterval = 1
        bill.seriesId = UUID()
        bill.account = account
        bill.createdAt = Date()
        bill.updatedAt = Date()
        return bill
    }

    private struct SpendRow {
        var year: Int
        var month: Int
        var day: Int
        var title: String
        var usd: String
        var btc: String
        var price: String
        var category: String
        var source: String
        var bill: String
        var linked: Bool
    }

    /// Strike spend rows for the three bills flagged Track in Bitcoin.
    private static let realSpendRows: [SpendRow] = [
        SpendRow(year: 2025, month: 1, day: 3, title: "HOA Dues", usd: "365.84", btc: "0.00382928", price: "96297.48", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 1, day: 3, title: "Mortgage", usd: "750.34", btc: "0.007859100000000001", price: "96233.67", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 1, day: 8, title: "XCEL ENERGY-MN", usd: "39.66", btc: "0.00041938", price: "95331.2", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 2, day: 4, title: "Mortgage", usd: "750.34", btc: "0.00762875", price: "99139.44", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 2, day: 4, title: "HOA Dues", usd: "445.89", btc: "0.00456748", price: "98399.99000000001", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 2, day: 7, title: "XCEL ENERGY-MN", usd: "40.9", btc: "0.00042536", price: "96929.66", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 3, day: 4, title: "HOA Dues", usd: "445.89", btc: "0.00537556", price: "83608.03", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 3, day: 4, title: "Mortgage", usd: "750.34", btc: "0.00900808", price: "83959.07000000001", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 3, day: 10, title: "XCEL ENERGY-MN", usd: "46.94", btc: "0.00057631", price: "82091.24000000001", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 4, day: 2, title: "HOA Dues", usd: "448.18", btc: "0.00534378", price: "84537.53999999999", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 4, day: 2, title: "Mortgage", usd: "750.34", btc: "0.0089607", price: "84403", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 4, day: 9, title: "XCEL ENERGY-MN", usd: "43.5", btc: "0.00056865", price: "77112.46000000001", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 5, day: 2, title: "HOA Dues", usd: "448.18", btc: "0.00465591", price: "97027.22", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 5, day: 2, title: "Mortgage", usd: "750.34", btc: "0.007829819999999999", price: "96593.53999999999", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 5, day: 8, title: "XCEL ENERGY-MN", usd: "40.03", btc: "0.00040773", price: "98962.55", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 6, day: 3, title: "Mortgage", usd: "750.34", btc: "0.00719097", price: "105174.96", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 6, day: 3, title: "HOA Dues", usd: "448.18", btc: "0.00429148", price: "105266.71", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 6, day: 9, title: "XCEL ENERGY-MN", usd: "48.15", btc: "0.00045999", price: "105502.29", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 7, day: 2, title: "HOA Dues", usd: "448.18", btc: "0.00425397", price: "106194.92", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 7, day: 2, title: "Mortgage", usd: "750.34", btc: "0.00710827", price: "106398.6", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 7, day: 9, title: "XCEL ENERGY-MN", usd: "91.87", btc: "0.00085173", price: "108719.9", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 8, day: 4, title: "HOA Dues", usd: "448.18", btc: "0.00396027", price: "114070.51", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 8, day: 4, title: "Mortgage", usd: "750.34", btc: "0.00662705", price: "114124.69", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 8, day: 7, title: "XCEL ENERGY-MN", usd: "112.56", btc: "0.00099172", price: "114407.29", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 9, day: 3, title: "HOA Dues", usd: "448.18", btc: "0.00407323", price: "110907.07", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 9, day: 3, title: "Mortgage", usd: "750.34", btc: "0.00682184", price: "110865.98", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 9, day: 8, title: "XCEL ENERGY-MN", usd: "101.62", btc: "0.00092451", price: "110793.83", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 10, day: 2, title: "Mortgage", usd: "787.67", btc: "0.00670308", price: "118444.06", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 10, day: 2, title: "HOA Dues", usd: "448.18", btc: "0.00381552", price: "118398.02", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 10, day: 14, title: "XCEL ENERGY-MN", usd: "68.43000000000001", btc: "0.00061538", price: "112077.09", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 11, day: 4, title: "Mortgage", usd: "787.67", btc: "0.00760601", price: "104383.24", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 11, day: 4, title: "HOA Dues", usd: "448.18", btc: "0.00424612", price: "106391.25", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 11, day: 13, title: "XCEL ENERGY-MN", usd: "48.05", btc: "0.00047217", price: "102568.99", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2025, month: 12, day: 2, title: "HOA Dues", usd: "448.18", btc: "0.00520411", price: "86806.39", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2025, month: 12, day: 2, title: "Mortgage", usd: "787.67", btc: "0.00913741", price: "86888.95", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2025, month: 12, day: 15, title: "XCEL ENERGY-MN", usd: "49.56", btc: "0.00055746", price: "89602.84", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 1, day: 5, title: "Mortgage", usd: "787.67", btc: "0.00860728", price: "92240.52", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 1, day: 5, title: "HOA Dues", usd: "467.14", btc: "0.00509959", price: "92332.91", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 1, day: 15, title: "XCEL ENERGY-MN", usd: "53.49", btc: "0.00056063", price: "96177.51", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 2, day: 3, title: "Mortgage", usd: "782.53", btc: "0.01007615", price: "78279.9", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 2, day: 3, title: "HOA Dues", usd: "467.14", btc: "0.0059894", price: "78615.55", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 2, day: 17, title: "XCEL ENERGY-MN", usd: "53.32", btc: "0.00078744", price: "68246.47", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 3, day: 3, title: "Mortgage", usd: "787.67", btc: "0.01169708", price: "67875.06", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 3, day: 3, title: "HOA Dues", usd: "467.14", btc: "0.00689806", price: "68259.77", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 3, day: 18, title: "XCEL ENERGY-MN", usd: "60.85", btc: "0.00082668", price: "74192.81", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 4, day: 2, title: "HOA Dues", usd: "467.14", btc: "0.00708034", price: "66566.3", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 4, day: 2, title: "Mortgage", usd: "787.67", btc: "0.01194674", price: "66537.50999999999", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 4, day: 27, title: "XCEL ENERGY-MN", usd: "55.48", btc: "0.00072926", price: "76762.75", category: "Utilities", source: "csv", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 5, day: 4, title: "HOA Dues", usd: "467.14", btc: "0.00585794", price: "80471.56", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 5, day: 4, title: "Mortgage", usd: "787.67", btc: "0.009881879999999999", price: "80424.21000000001", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 6, day: 2, title: "HOA Dues", usd: "467.14", btc: "0.0067304", price: "70027.83", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 6, day: 2, title: "Mortgage", usd: "787.67", btc: "0.01125004", price: "70639.1", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 6, day: 17, title: "XCEL ENERGY-MN", usd: "64.17", btc: "0.0009885600000000001", price: "65494.67", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 7, day: 2, title: "HOA Dues", usd: "467.14", btc: "0.007856119999999999", price: "59995.26", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 7, day: 2, title: "Mortgage", usd: "787.67", btc: "0.01312274", price: "60562.05", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 8, day: 3, title: "XCEL ENERGY-MN", usd: "122.95", btc: "0.00198232", price: "62578.19", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 8, day: 4, title: "HOA Dues", usd: "467.14", btc: "0.00741475", price: "63566.63", category: "Housing", source: "manual", bill: "HOA Dues", linked: false),
        SpendRow(year: 2026, month: 8, day: 11, title: "Mortgage", usd: "787.67", btc: "0.0124919", price: "63620.43", category: "Housing", source: "csv", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 8, day: 24, title: "XCEL ENERGY-MN", usd: "146.06", btc: "0.00190906", price: "77194.64999999999", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: false),
        SpendRow(year: 2026, month: 9, day: 1, title: "HOA Dues", usd: "471.33", btc: "0.0061003", price: "77263.41", category: "Housing", source: "manual", bill: "HOA Dues", linked: true),
        SpendRow(year: 2026, month: 9, day: 1, title: "Mortgage", usd: "794.74", btc: "0.0102538", price: "77506.88", category: "Housing", source: "manual", bill: "Mortgage", linked: true),
        SpendRow(year: 2026, month: 9, day: 25, title: "Xcel Energy", usd: "255.97", btc: "0.00304696", price: "84008.32000000001", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: true),
        SpendRow(year: 2026, month: 10, day: 2, title: "Mortgage", usd: "787.67", btc: "0.00931274", price: "85357.52", category: "Housing", source: "manual", bill: "Mortgage", linked: false),
        SpendRow(year: 2026, month: 11, day: 2, title: "HOA Dues", usd: "467.14", btc: "0.00615965", price: "76518.96000000001", category: "Housing", source: "csv", bill: "HOA Dues", linked: true),
        SpendRow(year: 2026, month: 11, day: 2, title: "Mortgage", usd: "787.67", btc: "0.01042627", price: "76224.77", category: "Housing", source: "csv", bill: "Mortgage", linked: true),
        SpendRow(year: 2026, month: 11, day: 17, title: "XCEL ENERGY-MN", usd: "50.41", btc: "0.00078792", price: "64549.7", category: "Utilities", source: "csv", bill: "Xcel Energy", linked: true),
        SpendRow(year: 2026, month: 11, day: 25, title: "HOA Dues", usd: "467.14", btc: "0.007794500433825", price: "59932", category: "Housing", source: "manual", bill: "HOA Dues", linked: true),
        SpendRow(year: 2026, month: 11, day: 25, title: "Mortgage", usd: "787.67", btc: "0.013142728425549", price: "59932", category: "Housing", source: "manual", bill: "Mortgage", linked: true),
        SpendRow(year: 2026, month: 12, day: 11, title: "Xcel Energy", usd: "50.5", btc: "0.00107772418797217", price: "46858", category: "Utilities", source: "manual", bill: "Xcel Energy", linked: true)
    ]
}
