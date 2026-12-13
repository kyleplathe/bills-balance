//
//  BitcoinPriceService.swift
//  BillsAndBalance
//
//  Created on 11/13/25.
//

import Foundation
import Combine
import os

private let historicalPriceLog = Logger(subsystem: "BillsAndBalance", category: "BitcoinPrice")

class BitcoinPriceService: ObservableObject {
    static let shared = BitcoinPriceService()

    @Published var btcToUsdRate: Decimal = 0
    @Published var lastUpdateTime: Date?
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var showInBitcoin: Bool = false
    /// True when at least one daily BTC-USD close is cached. False when every historical fetch failed.
    @Published var historicalPricesAvailable: Bool = false

    private var refreshTask: Task<Void, Never>?
    private let cacheRateKey = "btcToUsdRate"
    private let cacheDateKey = "btcToUsdRateDate"
    private let refreshInterval: TimeInterval = 180
    private var isActive = false
    private let historicalFetchLock = NSLock()
    private var historicalFetchTask: Task<Void, Never>?
    private var historicalCacheGeneration = 0
    private var memoryPrices: [String: Double]?
    private var memoryDates: [Date] = []

    private init() {
        loadCachedRate()
        historicalPricesAvailable = !loadHistoricalCache().isEmpty
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        fetchBitcoinPrice()
        startPeriodicUpdates()
    }

    func deactivate() {
        isActive = false
        refreshTask?.cancel()
        refreshTask = nil
        showInBitcoin = false
    }

    private func loadCachedRate() {
        let stored = UserDefaults.standard.double(forKey: cacheRateKey)
        if stored > 0 {
            btcToUsdRate = Decimal(stored)
            lastUpdateTime = UserDefaults.standard.object(forKey: cacheDateKey) as? Date
        }
    }

    private func cacheRate(_ rate: Decimal) {
        UserDefaults.standard.set((rate as NSDecimalNumber).doubleValue, forKey: cacheRateKey)
        UserDefaults.standard.set(Date(), forKey: cacheDateKey)
    }

    private func startPeriodicUpdates() {
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64((self?.refreshInterval ?? 180) * 1_000_000_000))
                await self?.refreshPrice()
            }
        }
    }

    func fetchBitcoinPrice() {
        Task { await refreshPrice() }
    }

    func refreshPrice() async {
        guard isActive else { return }
        let alreadyLoading = await MainActor.run { isLoading }
        guard !alreadyLoading else { return }
        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }

        do {
            let rate = try await CoinGeckoClient.fetchBitcoinUSDPrice()
            await MainActor.run {
                btcToUsdRate = rate
                lastUpdateTime = Date()
                errorMessage = nil
                isLoading = false
                cacheRate(rate)
            }
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isLoading = false
            }
            #if DEBUG
            print("Bitcoin price fetch error: \(error)")
            #endif
        }
    }

    func convertBTCToUSD(_ btcAmount: Decimal) -> Decimal {
        return btcAmount * btcToUsdRate
    }

    func convertUSDtoBTC(_ usdAmount: Decimal) -> Decimal {
        guard btcToUsdRate > 0 else { return 0 }
        return usdAmount / btcToUsdRate
    }

    func formatAsSats(_ usdAmount: Decimal) -> String {
        guard btcToUsdRate > 0 else { return "…" }
        let btcAmount = convertUSDtoBTC(usdAmount)
        if btcAmount >= 1 {
            let doubleValue = (btcAmount as NSDecimalNumber).doubleValue
            return String(format: "%.8f BTC", doubleValue)
        } else {
            let sats = btcAmount * 100_000_000
            let satsDouble = (sats as NSDecimalNumber).doubleValue
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            formatter.usesGroupingSeparator = true
            formatter.maximumFractionDigits = 0
            let formattedSats = formatter.string(from: NSNumber(value: satsDouble)) ?? String(format: "%.0f", satsDouble)
            return "\(formattedSats) sats"
        }
    }

    func formatAsSatsWithUSD(_ usdAmount: Decimal) -> (sats: String, usd: String) {
        let satsString = formatAsSats(usdAmount)
        let usdString = String(format: "$%.2f", (usdAmount as NSDecimalNumber).doubleValue)
        return (satsString, usdString)
    }

    // MARK: - Historical daily prices

    private static let historicalCacheKey = "btcHistoricalDailyPrices"
    private static let historicalFetchedKey = "btcHistoricalDailyPricesFetchedAt"
    private static let historicalFailureKey = "btcHistoricalDailyPricesFailedAt"
    private static let historicalSuccessInterval: TimeInterval = 86_400
    private static let historicalFailureBackoff: TimeInterval = 60 * 60
    private static let historicalNearestGap: TimeInterval = 45 * 24 * 60 * 60

    /// Shared UTC day key. Touch only while holding `historicalFetchLock` — DateFormatter is not thread-safe.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var cachedHistoricalDayCount: Int {
        historicalFetchLock.lock()
        defer { historicalFetchLock.unlock() }
        return loadHistoricalCacheUnlocked().count
    }

    /// Clears the in-memory and UserDefaults price cache for a test, then restores the previous cache.
    func isolateHistoricalCacheForTesting() -> () -> Void {
        historicalFetchLock.lock()
        let prices = loadHistoricalCacheUnlocked()
        let fetchedAt = UserDefaults.standard.object(forKey: Self.historicalFetchedKey) as? Date
        let failedAt = UserDefaults.standard.object(forKey: Self.historicalFailureKey) as? Date
        historicalCacheGeneration += 1
        let inFlight = historicalFetchTask
        historicalFetchTask = nil
        setMemoryPricesUnlocked([:])
        UserDefaults.standard.removeObject(forKey: Self.historicalCacheKey)
        UserDefaults.standard.removeObject(forKey: Self.historicalFetchedKey)
        UserDefaults.standard.removeObject(forKey: Self.historicalFailureKey)
        historicalFetchLock.unlock()
        inFlight?.cancel()
        historicalPricesAvailable = false

        return { [weak self] in
            guard let self else { return }
            self.historicalFetchLock.lock()
            self.historicalCacheGeneration += 1
            let inFlight = self.historicalFetchTask
            self.historicalFetchTask = nil
            self.setMemoryPricesUnlocked(prices)
            if prices.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.historicalCacheKey)
            } else {
                UserDefaults.standard.set(prices, forKey: Self.historicalCacheKey)
            }
            if let fetchedAt {
                UserDefaults.standard.set(fetchedAt, forKey: Self.historicalFetchedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.historicalFetchedKey)
            }
            if let failedAt {
                UserDefaults.standard.set(failedAt, forKey: Self.historicalFailureKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.historicalFailureKey)
            }
            self.historicalFetchLock.unlock()
            inFlight?.cancel()
            self.historicalPricesAvailable = !prices.isEmpty
        }
    }

    private func loadHistoricalCache() -> [String: Double] {
        historicalFetchLock.lock()
        defer { historicalFetchLock.unlock() }
        return loadHistoricalCacheUnlocked()
    }

    private func loadHistoricalCacheUnlocked() -> [String: Double] {
        if let memoryPrices { return memoryPrices }
        let stored = UserDefaults.standard.dictionary(forKey: Self.historicalCacheKey) as? [String: Double] ?? [:]
        setMemoryPricesUnlocked(stored)
        return stored
    }

    private func setMemoryPricesUnlocked(_ prices: [String: Double]) {
        memoryPrices = prices
        memoryDates = prices.keys.compactMap { Self.dayFormatter.date(from: $0) }.sorted()
    }

    private func storeHistoricalCacheUnlocked(_ prices: [String: Double]) {
        setMemoryPricesUnlocked(prices)
        UserDefaults.standard.set(prices, forKey: Self.historicalCacheKey)
    }

    /// Nearest cached day on or before `day`. `memoryDates` is kept sorted.
    private func nearestCachedDayUnlocked(onOrBefore day: Date) -> Date? {
        let dates = memoryDates
        var low = 0
        var high = dates.count
        while low < high {
            let mid = low + (high - low) / 2
            if dates[mid] <= day {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low > 0 else { return nil }
        return dates[low - 1]
    }

    /// USD price on `date`'s UTC day, or a nearby earlier cached day (not a later year).
    /// Far-away later prices would flatten the backtest to ~0% change.
    func historicalUSDPrice(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Decimal? {
        var utcCal = calendar
        utcCal.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let day = utcCal.startOfDay(for: date)
        historicalFetchLock.lock()
        defer { historicalFetchLock.unlock() }
        let cache = loadHistoricalCacheUnlocked()
        let key = Self.dayFormatter.string(from: day)
        if let value = cache[key], value > 0 {
            return Decimal(value)
        }
        guard let prior = nearestCachedDayUnlocked(onOrBefore: day),
              day.timeIntervalSince(prior) <= Self.historicalNearestGap,
              let value = cache[Self.dayFormatter.string(from: prior)], value > 0 else {
            return nil
        }
        return Decimal(value)
    }

    func ensureHistoricalPrices(from start: Date, to end: Date = Date()) async {
        let task: Task<Void, Never> = historicalFetchLock.withLock {
            if let historicalFetchTask { return historicalFetchTask }
            let generation = historicalCacheGeneration
            let created = Task { [weak self] in
                guard let self else { return }
                await self.performEnsureHistoricalPrices(from: start, to: end, generation: generation)
            }
            historicalFetchTask = created
            return created
        }
        await task.value
        historicalFetchLock.withLock {
            if historicalFetchTask == task {
                historicalFetchTask = nil
            }
        }
    }

    private func performEnsureHistoricalPrices(from start: Date, to end: Date, generation: Int) async {
        let decision = historicalFetchLock.withLock { fetchDecisionUnlocked(from: start, to: end, generation: generation) }
        let cache: [String: Double]
        let startDay: Date
        let endDay: Date
        switch decision {
        case .skip(let available):
            await publishHistoricalAvailability(available)
            return
        case .fetch(let snapshot, let fetchStart, let fetchEnd):
            cache = snapshot
            startDay = fetchStart
            endDay = fetchEnd
        }
        guard !Task.isCancelled else { return }

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let historyFloor = CoinbaseExchangeClient.historyFloor
        let fetchStart = max(historyFloor, startDay)
        let coinbase = await CoinbaseExchangeClient.fetchDailyCloses(from: fetchStart, to: endDay)
        guard !Task.isCancelled else { return }
        var incoming: [(Date, Double)] = coinbase.candles.map { ($0.0, ($0.1 as NSDecimalNumber).doubleValue) }
        let failed = coinbase.failure != nil
        if let failure = coinbase.failure {
            logHistoricalFailure("Coinbase BTC-USD candles: \(failure)")
            do {
                let recent = try await CoinGeckoClient.fetchBitcoinMarketChart(days: 365)
                incoming.append(contentsOf: recent.map { ($0.0, ($0.1 as NSDecimalNumber).doubleValue) })
            } catch {
                logHistoricalFailure("CoinGecko 365-day fallback: \(error.localizedDescription)")
            }
        }
        guard !Task.isCancelled else { return }

        let available = historicalFetchLock.withLock { () -> Bool in
            guard generation == historicalCacheGeneration else { return !loadHistoricalCacheUnlocked().isEmpty }
            var merged = cache
            for (day, price) in incoming {
                merged[Self.dayFormatter.string(from: utcCal.startOfDay(for: day))] = price
            }
            if merged != cache {
                storeHistoricalCacheUnlocked(merged)
            }
            let now = Date()
            UserDefaults.standard.set(now, forKey: Self.historicalFetchedKey)
            if failed {
                UserDefaults.standard.set(now, forKey: Self.historicalFailureKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.historicalFailureKey)
            }
            return !merged.isEmpty
        }
        await publishHistoricalAvailability(available)
    }

    private enum HistoricalFetchDecision {
        case skip(Bool)
        case fetch([String: Double], Date, Date)
    }

    /// Call with `historicalFetchLock` held.
    private func fetchDecisionUnlocked(from start: Date, to end: Date, generation: Int) -> HistoricalFetchDecision {
        let cache = loadHistoricalCacheUnlocked()
        let available = !cache.isEmpty
        guard generation == historicalCacheGeneration else { return .skip(available) }

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let startDay = utcCal.startOfDay(for: start)
        let endDay = utcCal.startOfDay(for: end)
        let now = Date()
        if let failedAt = UserDefaults.standard.object(forKey: Self.historicalFailureKey) as? Date,
           now.timeIntervalSince(failedAt) < Self.historicalFailureBackoff {
            return .skip(available)
        }
        let lastFetch = UserDefaults.standard.object(forKey: Self.historicalFetchedKey) as? Date
        let failed = UserDefaults.standard.object(forKey: Self.historicalFailureKey) as? Date != nil
        // A finished success is fresh for a day, including when the cache did not change.
        // Gap-scan misses must not start another full-history download on the next report load.
        if !failed, let lastFetch, now.timeIntervalSince(lastFetch) <= Self.historicalSuccessInterval {
            return .skip(available)
        }
        let missing = historicalRangeIsMissingUnlocked(cache, from: startDay, to: endDay, calendar: utcCal)
        let cacheStale = lastFetch.map { now.timeIntervalSince($0) > Self.historicalSuccessInterval } ?? true
        guard missing || cacheStale || failed else { return .skip(available) }
        return .fetch(cache, startDay, endDay)
    }

    /// Call with `historicalFetchLock` held. `memoryDates` matches `cache`.
    private func historicalRangeIsMissingUnlocked(
        _ cache: [String: Double],
        from startDay: Date,
        to endDay: Date,
        calendar: Calendar
    ) -> Bool {
        if cache.isEmpty { return true }
        if let earliest = memoryDates.first,
           earliest > calendar.date(byAdding: .day, value: 45, to: startDay) ?? startDay {
            return true
        }
        var cursor = startDay
        while cursor <= endDay {
            if cache[Self.dayFormatter.string(from: cursor)] == nil {
                return true
            }
            guard let next = calendar.date(byAdding: .day, value: 30, to: cursor) else { break }
            cursor = next
        }
        return false
    }

    private func logHistoricalFailure(_ message: String) {
        let line = "Bitcoin historical price fetch error: \(message)"
        historicalPriceLog.error("\(line, privacy: .public)")
        print(line)
    }

    private func publishHistoricalAvailability(_ available: Bool) async {
        await MainActor.run { historicalPricesAvailable = available }
    }
}

enum CoinGeckoClient {
    enum ClientError: LocalizedError {
        case invalidURL
        case httpStatus(Int)
        case missingPrice
        case rateLimited

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "Invalid CoinGecko URL"
            case .httpStatus(let code):
                return "CoinGecko HTTP \(code)"
            case .missingPrice:
                return "CoinGecko response was missing a Bitcoin price"
            case .rateLimited:
                return "CoinGecko rate limited the request"
            }
        }
    }

    static func fetchBitcoinUSDPrice() async throws -> Decimal {
        guard let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=bitcoin&vs_currencies=usd") else {
            throw ClientError.invalidURL
        }

        var lastError: Error = ClientError.missingPrice
        for attempt in 0..<3 {
            if attempt > 0 {
                let delay = UInt64(pow(2.0, Double(attempt)) * 400_000_000)
                try await Task.sleep(nanoseconds: delay)
            }

            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("BillsAndBalance/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 429 {
                        lastError = ClientError.rateLimited
                        continue
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw ClientError.httpStatus(http.statusCode)
                    }
                }
                return try CoinGeckoPriceParser.parseUSD(from: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    static func fetchBitcoinMarketChart(days: Int) async throws -> [(Date, Decimal)] {
        try await fetchBitcoinMarketChart(daysParameter: String(max(1, days)), includeDailyInterval: true)
    }

    static func fetchFullBitcoinMarketChart() async throws -> [(Date, Decimal)] {
        try await fetchBitcoinMarketChart(daysParameter: "max", includeDailyInterval: false)
    }

    private static func fetchBitcoinMarketChart(daysParameter: String, includeDailyInterval: Bool) async throws -> [(Date, Decimal)] {
        var urlString = "https://api.coingecko.com/api/v3/coins/bitcoin/market_chart?vs_currency=usd&days=\(daysParameter)"
        if includeDailyInterval {
            urlString += "&interval=daily"
        }
        guard let url = URL(string: urlString) else {
            throw ClientError.invalidURL
        }

        var lastError: Error = ClientError.missingPrice
        for attempt in 0..<3 {
            if attempt > 0 {
                let delay = UInt64(pow(2.0, Double(attempt)) * 400_000_000)
                try await Task.sleep(nanoseconds: delay)
            }

            var request = URLRequest(url: url)
            request.timeoutInterval = daysParameter == "max" ? 60 : 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("BillsAndBalance/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 429 {
                        lastError = ClientError.rateLimited
                        continue
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw ClientError.httpStatus(http.statusCode)
                    }
                }
                return try CoinGeckoMarketChartParser.parse(from: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

enum CoinGeckoPriceParser {
    static func parseUSD(from data: Data) throws -> Decimal {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CoinGeckoClient.ClientError.missingPrice
        }

        if let status = json["status"] as? [String: Any] {
            if let code = status["error_code"] as? Int, code != 0 {
                if code == 429 {
                    throw CoinGeckoClient.ClientError.rateLimited
                }
                throw CoinGeckoClient.ClientError.httpStatus(code)
            }
        }

        let bitcoin = json["bitcoin"] as? [String: Any]
        let raw = bitcoin?["usd"]
        let value: Double?
        switch raw {
        case let number as NSNumber:
            value = number.doubleValue
        case let number as Double:
            value = number
        case let number as Int:
            value = Double(number)
        case let string as String:
            value = Double(string)
        default:
            value = nil
        }

        guard let value, value > 0 else {
            throw CoinGeckoClient.ClientError.missingPrice
        }
        return Decimal(value)
    }
}

enum CoinGeckoMarketChartParser {
    static func parse(from data: Data) throws -> [(Date, Decimal)] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CoinGeckoClient.ClientError.missingPrice
        }
        if let status = json["status"] as? [String: Any],
           let code = status["error_code"] as? Int, code != 0 {
            if code == 429 { throw CoinGeckoClient.ClientError.rateLimited }
            throw CoinGeckoClient.ClientError.httpStatus(code)
        }
        guard let prices = json["prices"] as? [[Any]] else {
            throw CoinGeckoClient.ClientError.missingPrice
        }
        var result: [(Date, Decimal)] = []
        for row in prices {
            guard row.count >= 2 else { continue }
            let ms: Double
            if let n = row[0] as? NSNumber {
                ms = n.doubleValue
            } else if let n = row[0] as? Double {
                ms = n
            } else {
                continue
            }
            let value: Double?
            switch row[1] {
            case let n as NSNumber:
                value = n.doubleValue
            case let n as Double:
                value = n
            case let n as Int:
                value = Double(n)
            default:
                value = nil
            }
            guard let value, value > 0 else { continue }
            result.append((Date(timeIntervalSince1970: ms / 1000), Decimal(value)))
        }
        guard !result.isEmpty else { throw CoinGeckoClient.ClientError.missingPrice }
        return result
    }
}

enum CoinbaseExchangeClient {
    struct FetchResult {
        var candles: [(Date, Decimal)]
        var failure: String?
    }

    static let maxCandles = 300
    /// Coinbase treats start and end as inclusive, so a 299-day span is 300 daily candles.
    static let chunkSpanDays = 299

    static var historyFloor: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: 2018, month: 12, day: 1))!
    }

    static func dailyChunkRanges(from start: Date, to end: Date, calendar: Calendar) -> [(start: Date, end: Date)] {
        var ranges: [(start: Date, end: Date)] = []
        var cursor = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        guard cursor <= last else { return [] }
        while cursor <= last {
            let proposed = calendar.date(byAdding: .day, value: chunkSpanDays, to: cursor) ?? last
            let chunkEnd = min(proposed, last)
            ranges.append((cursor, chunkEnd))
            if chunkEnd >= last { break }
            guard let next = calendar.date(byAdding: .day, value: 1, to: chunkEnd) else { break }
            cursor = next
        }
        return ranges
    }

    static func fetchDailyCloses(from start: Date, to end: Date) async -> FetchResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let ranges = dailyChunkRanges(from: start, to: end, calendar: calendar)
        guard !ranges.isEmpty else {
            return FetchResult(candles: [], failure: "Coinbase candle range was empty")
        }
        var candles: [(Date, Decimal)] = []
        for range in ranges {
            do {
                candles.append(contentsOf: try await fetchChunk(start: range.start, end: range.end))
            } catch {
                return FetchResult(candles: candles, failure: error.localizedDescription)
            }
        }
        if candles.isEmpty {
            return FetchResult(candles: [], failure: "Coinbase returned no BTC-USD candles")
        }
        return FetchResult(candles: candles, failure: nil)
    }

    static func parseDailyCloses(from data: Data) throws -> [(Date, Decimal)] {
        let json = try JSONSerialization.jsonObject(with: data)
        if let object = json as? [String: Any] {
            let message = object["message"] as? String ?? "Coinbase candle response was not a candle list"
            throw ClientError.message(message)
        }
        guard let rows = json as? [[Any]] else {
            throw ClientError.message("Coinbase candle response was not a candle list")
        }
        var result: [(Date, Decimal)] = []
        for row in rows {
            guard row.count >= 5 else { continue }
            let seconds: Double
            if let number = row[0] as? NSNumber {
                seconds = number.doubleValue
            } else if let number = row[0] as? Int {
                seconds = Double(number)
            } else {
                continue
            }
            let close: Double?
            switch row[4] {
            case let number as NSNumber:
                close = number.doubleValue
            case let number as Double:
                close = number
            case let number as Int:
                close = Double(number)
            case let string as String:
                close = Double(string)
            default:
                close = nil
            }
            guard let close, close > 0 else { continue }
            result.append((Date(timeIntervalSince1970: seconds), Decimal(close)))
        }
        return result
    }

    enum ClientError: LocalizedError {
        case invalidURL
        case httpStatus(Int, String)
        case message(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "Invalid Coinbase URL"
            case .httpStatus(let code, let body):
                return "Coinbase HTTP \(code)\(body.isEmpty ? "" : ": \(body)")"
            case .message(let message):
                return message
            }
        }
    }

    private static func fetchChunk(start: Date, end: Date) async throws -> [(Date, Decimal)] {
        var components = URLComponents(string: "https://api.exchange.coinbase.com/products/BTC-USD/candles")
        components?.queryItems = [
            URLQueryItem(name: "granularity", value: "86400"),
            URLQueryItem(name: "start", value: isoString(start)),
            URLQueryItem(name: "end", value: isoString(end))
        ]
        guard let url = components?.url else { throw ClientError.invalidURL }

        var lastError: Error = ClientError.message("Coinbase candle request failed")
        for attempt in 0..<3 {
            if attempt > 0 {
                let delay = UInt64(pow(2.0, Double(attempt)) * 400_000_000)
                try await Task.sleep(nanoseconds: delay)
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("BillsAndBalance/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 429 {
                        lastError = ClientError.httpStatus(429, "rate limited")
                        continue
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        let body = String(data: data, encoding: .utf8) ?? ""
                        throw ClientError.httpStatus(http.statusCode, String(body.prefix(180)))
                    }
                }
                return try parseDailyCloses(from: data)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ClientError {
                throw error
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
