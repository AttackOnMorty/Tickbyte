import Foundation
import os.log

extension Notification.Name {
    static let connectionStateChanged = Notification.Name("ConnectionStateChanged")
}

enum WebSocketError: Error {
    case invalidURL
    case networkError(Error)
}

/// A Binance `@miniTicker` message. Decodes only the last price (`c`) into a typed struct,
/// chosen for type-safety over an untyped `[String: Any]` cast.
///
/// The mini ticker pushes once a second — the rate the UI refreshes at. The `@trade`
/// stream it replaced pushed every trade, 50+ a second for BTC in an ordinary market, and
/// decoding them all on the main actor kept the app at 10–60% CPU with the panel closed.
struct TickerMessage: Decodable {
    let price: String

    private enum CodingKeys: String, CodingKey { case price = "c" }

    private static let decoder = JSONDecoder()

    static func price(fromJSON text: String) -> String? {
        // Fast zero-allocation UTF-8 scan for `"c":"..."` in Binance `@miniTicker` objects,
        // falling back to `JSONDecoder` only for escaped strings or unusual payloads.
        if let fast = scanPriceFast(text) {
            return fast
        }
        guard let data = text.data(using: .utf8),
              let message = try? decoder.decode(TickerMessage.self, from: data) else {
            return nil
        }
        return message.price
    }

    /// Scans a flat JSON object's UTF-8 bytes for `"c":"<value>"` without allocating `Data`
    /// or invoking `JSONDecoder`. Returns `nil` to signal fallback (or invalid JSON).
    private static func scanPriceFast(_ text: String) -> String? {
        return text.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            let count = bytes.count
            guard count >= 7 else { return nil }

            func isWS(_ b: UInt8) -> Bool {
                b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
            }

            var start = 0
            while start < count && isWS(bytes[start]) { start += 1 }
            var end = count - 1
            while end >= start && isWS(bytes[end]) { end -= 1 }
            guard start < end, bytes[start] == 0x7B /* '{' */, bytes[end] == 0x7D /* '}' */ else {
                return nil
            }

            var i = start + 1
            var depth = 0
            while i < end {
                let b = bytes[i]
                if b == 0x22 /* '"' */ {
                    let strStart = i + 1
                    i += 1
                    var hasEscape = false
                    while i < end {
                        let c = bytes[i]
                        if c == 0x5C /* '\\' */ {
                            hasEscape = true
                            i += 2
                            continue
                        }
                        if c == 0x22 /* '"' */ { break }
                        i += 1
                    }
                    guard i < end else { return nil }
                    let strEnd = i
                    i += 1 // past closing quote

                    // Only inspect top-level key `"c"`
                    if depth == 0 && !hasEscape && (strEnd - strStart) == 1 && bytes[strStart] == 0x63 /* 'c' */ {
                        var j = i
                        while j < end && isWS(bytes[j]) { j += 1 }
                        if j < end && bytes[j] == 0x3A /* ':' */ {
                            j += 1
                            while j < end && isWS(bytes[j]) { j += 1 }
                            guard j < end && bytes[j] == 0x22 /* '"' */ else { return nil }
                            let valStart = j + 1
                            j += 1
                            while j < end {
                                let c = bytes[j]
                                if c == 0x5C /* '\\' */ { return nil } // let JSONDecoder unescape
                                if c == 0x22 /* '"' */ {
                                    return String(decoding: bytes[valStart..<j], as: UTF8.self)
                                }
                                j += 1
                            }
                            return nil
                        }
                    }
                    continue
                } else if b == 0x7B || b == 0x5B {
                    depth += 1
                } else if b == 0x7D || b == 0x5D {
                    depth -= 1
                }
                i += 1
            }
            return nil
        } ?? nil
    }
}

/// The subset of Binance's UTC trading-day ticker used by the app. Unlike `/ticker/24hr`,
/// this begins at the exchange-standard 00:00 UTC boundary.
struct TradingDayTicker: Decodable {
    let lastPrice: String
    let priceChangePercent: String
    let openPrice: String?
}

/// One five-minute close in the current UTC trading day.
struct DayChartPoint: Equatable {
    let openTime: Int64
    let close: Double
}

enum DayChartData {
    /// Binance klines are positional arrays (`[[openTime, open, high, low, close, ...], ...]`).
    /// Parses the UTF-8 wire bytes directly into typed `DayChartPoint` values without boxing
    /// thousands of Objective-C `NSArray`/`NSNumber`/`NSString` objects via `JSONSerialization`.
    static func points(from data: Data) -> [DayChartPoint]? {
        return data.withUnsafeBytes { rawBuffer -> [DayChartPoint]? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            var i = 0

            @inline(__always)
            func skipWS() {
                while i < count {
                    let b = bytes[i]
                    if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                        i += 1
                    } else {
                        break
                    }
                }
            }

            @inline(__always)
            func parseInt64() -> Int64? {
                skipWS()
                guard i < count else { return nil }
                var negative = false
                if bytes[i] == 0x2D /* '-' */ {
                    negative = true
                    i += 1
                }
                guard i < count, bytes[i] >= 0x30 && bytes[i] <= 0x39 else { return nil }
                var value: Int64 = 0
                while i < count {
                    let b = bytes[i]
                    guard b >= 0x30 && b <= 0x39 else { break }
                    let digit = Int64(b - 0x30)
                    let (mul, overflow1) = value.multipliedReportingOverflow(by: 10)
                    if overflow1 { return nil }
                    let (sum, overflow2) = mul.addingReportingOverflow(digit)
                    if overflow2 { return nil }
                    value = sum
                    i += 1
                }
                return negative ? -value : value
            }

            @inline(__always)
            func parseStringSlice() -> Range<Int>? {
                skipWS()
                guard i < count, bytes[i] == 0x22 /* '"' */ else { return nil }
                i += 1
                let start = i
                while i < count {
                    let b = bytes[i]
                    if b == 0x5C /* '\\' */ {
                        i += 2
                        continue
                    }
                    if b == 0x22 /* '"' */ {
                        let end = i
                        i += 1
                        return start..<end
                    }
                    i += 1
                }
                return nil
            }

            @inline(__always)
            func skipValue() -> Bool {
                skipWS()
                guard i < count else { return false }
                let b = bytes[i]
                if b == 0x22 /* '"' */ {
                    return parseStringSlice() != nil
                } else if b == 0x5B || b == 0x7B {
                    var depth = 0
                    while i < count {
                        let c = bytes[i]
                        if c == 0x22 {
                            guard parseStringSlice() != nil else { return false }
                            continue
                        } else if c == 0x5B || c == 0x7B {
                            depth += 1
                        } else if c == 0x5D || c == 0x7D {
                            depth -= 1
                            i += 1
                            if depth == 0 { return true }
                            continue
                        }
                        i += 1
                    }
                    return false
                } else {
                    let start = i
                    while i < count {
                        let c = bytes[i]
                        if c == 0x2C || c == 0x5D || c == 0x7D || c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                            break
                        }
                        i += 1
                    }
                    return i > start
                }
            }

            @inline(__always)
            func parseFastDouble(in range: Range<Int>) -> Double? {
                var idx = range.lowerBound
                let end = range.upperBound
                guard idx < end else { return nil }
                var negative = false
                if bytes[idx] == 0x2D /* '-' */ {
                    negative = true
                    idx += 1
                    guard idx < end else { return nil }
                }
                var intPart: UInt64 = 0
                var fracPart: UInt64 = 0
                var fracDigits = 0
                var sawDigit = false
                var sawDot = false
                while idx < end {
                    let b = bytes[idx]
                    if b >= 0x30 && b <= 0x39 {
                        sawDigit = true
                        let d = UInt64(b - 0x30)
                        if !sawDot {
                            if intPart > 900_000_000_000_000_000 { return nil }
                            intPart = intPart &* 10 &+ d
                        } else if fracDigits < 15 {
                            fracPart = fracPart &* 10 &+ d
                            fracDigits += 1
                        }
                    } else if b == 0x2E /* '.' */ && !sawDot {
                        sawDot = true
                    } else {
                        // Scientific notation or unusual syntax: fall back to Swift Double(_:)
                        let str = String(decoding: bytes[range], as: UTF8.self)
                        guard let val = Double(str), val.isFinite else { return nil }
                        return val
                    }
                    idx += 1
                }
                guard sawDigit else { return nil }
                var result = Double(intPart)
                if fracDigits > 0 {
                    // Exact powers of 10 up to 10^15
                    var divisor = 1.0
                    for _ in 0..<fracDigits { divisor *= 10.0 }
                    result += Double(fracPart) / divisor
                }
                return negative ? -result : result
            }

            skipWS()
            guard i < count, bytes[i] == 0x5B /* '[' */ else { return nil }
            i += 1

            var result: [DayChartPoint] = []
            result.reserveCapacity(min(288, max(16, count / 100)))

            skipWS()
            if i < count && bytes[i] == 0x5D /* ']' */ {
                i += 1
                skipWS()
                return i == count ? result : nil
            }

            while i < count {
                skipWS()
                guard i < count, bytes[i] == 0x5B /* '[' */ else { return nil }
                i += 1

                // Field 0: openTime (Int64)
                guard let openTime = parseInt64() else { return nil }

                // Fields 1..3: open, high, low (skip)
                for _ in 0..<3 {
                    skipWS()
                    guard i < count, bytes[i] == 0x2C /* ',' */ else { return nil }
                    i += 1
                    guard skipValue() else { return nil }
                }

                // Field 4: close (quoted numeric string)
                skipWS()
                guard i < count, bytes[i] == 0x2C /* ',' */ else { return nil }
                i += 1
                guard let closeRange = parseStringSlice(),
                      let close = parseFastDouble(in: closeRange),
                      close.isFinite else { return nil }

                result.append(DayChartPoint(openTime: openTime, close: close))

                // Fast-skip remaining fields in this kline row until closing ']'
                var inQuote = false
                var depth = 0
                var closedRow = false
                while i < count {
                    let c = bytes[i]
                    if inQuote {
                        if c == 0x5C /* '\\' */ {
                            i += 2
                            continue
                        }
                        if c == 0x22 /* '"' */ { inQuote = false }
                    } else {
                        if c == 0x22 { inQuote = true }
                        else if c == 0x5B || c == 0x7B { depth += 1 }
                        else if c == 0x7D {
                            if depth == 0 { return nil }
                            depth -= 1
                        } else if c == 0x5D {
                            if depth == 0 {
                                i += 1
                                closedRow = true
                                break
                            }
                            depth -= 1
                        }
                    }
                    i += 1
                }
                guard closedRow else { return nil }

                skipWS()
                guard i < count else { return nil }
                if bytes[i] == 0x5D /* ']' */ {
                    i += 1
                    skipWS()
                    return i == count ? result : nil
                }
                guard bytes[i] == 0x2C /* ',' */ else { return nil }
                i += 1
            }

            return nil
        }
    }

    static func utcDayStartMilliseconds(for date: Date) -> Int64 {
        let seconds = Int64(floor(date.timeIntervalSince1970))
        let daySeconds: Int64 = 86_400
        let dayStartSeconds = seconds >= 0
            ? (seconds / daySeconds) * daySeconds
            : ((seconds - (daySeconds - 1)) / daySeconds) * daySeconds
        return dayStartSeconds * 1_000
    }

    /// Combines the UTC-day kline closes with the exact 00:00 UTC `openPrice` (so the
    /// chart's open reference line agrees with the `%` change) and the latest live price
    /// (so the sparkline's end dot stays in sync with the ticking figure).
    static func series(closes: [Double], openPrice: String?, livePrice: Double?) -> [Double] {
        let open: Double?
        if let openPrice, let parsed = Double(openPrice), parsed.isFinite, parsed > 0 {
            open = parsed
        } else {
            open = nil
        }
        return series(closes: closes, openValue: open, livePrice: livePrice)
    }

    static func series(closes: [Double], openValue: Double?, livePrice: Double?) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(closes.count + 2)
        if let openValue, openValue.isFinite, openValue > 0 {
            result.append(openValue)
        }
        result.append(contentsOf: closes)
        if let livePrice, livePrice.isFinite, livePrice > 0, !result.isEmpty {
            result.append(livePrice)
        }
        return result
    }
}

enum ConnectionState {
    case disconnected
    case connecting
    case connected
    case error(WebSocketError)
}

@MainActor
class WebSocketManager {
    // All mutable state below is confined to the main actor. The only off-actor work is
    // the network I/O itself, which hops back to the main actor before touching any of it.

    /// Formatted display strings (already through `PriceFormatter.price`).
    var prices: [String: String] = [:]
    /// Numeric last prices (from REST seed or live `@miniTicker`) for sparkline sync.
    var rawPrices: [String: Double] = [:]
    var selectedSymbols: [String] = SymbolCatalog.supported
    /// Raw UTC trading-day change strings (e.g. "2.50"), formatted at display time.
    /// Stored raw so the colour decision parses the number directly instead of
    /// round-tripping a formatted string — do not pre-format here.
    var priceChanges: [String: String] = [:]
    /// Parsed UTC trading-day change values so 1 Hz panel ticks avoid re-parsing strings.
    var priceChangeValues: [String: Double] = [:]
    /// Raw UTC trading-day open prices from `/ticker/tradingDay`, so live `@miniTicker`
    /// prints can keep `priceChanges` in sync while the panel stays open.
    var openPrices: [String: String] = [:]
    /// Parsed open prices cached alongside `openPrices` to avoid repeated `Double` parsing.
    var openPriceValues: [String: Double] = [:]
    /// When each price was last written. A lost feed shows this beside its frozen price.
    var priceTimes: [String: Date] = [:]
    var dayChartPoints: [String: [DayChartPoint]] = [:]
    /// Pre-extracted close arrays cached whenever `dayChartPoints` updates, avoiding a
    /// 288-element `.map(\.close)` allocation per coin on every 1 Hz panel refresh.
    var dayChartCloses: [String: [Double]] = [:]
    var unavailableDayCharts: Set<String> = []
    var connectionStates: [String: ConnectionState] = [:]
    /// Symbols that have failed and have not yet re-established a live connection.
    /// Prevents background backoff retries from flashing `CONNECTING` over `LOST`.
    var failedSinceLastConnect: Set<String> = []

    /// The fixed set of coins the app supports (mirrors the old `availableCurrencies`).
    let availableSymbols = SymbolCatalog.supported

    /// Set by the panel controller as it opens and closes. Connection changes are only
    /// published while the panel is visible (F7). Prices are never published: the UI reads
    /// them on its own 1 Hz tick, so a message never triggers a redraw of its own.
    var isPanelVisible = false

    private var webSocketTasks: [String: URLSessionWebSocketTask] = [:]
    private var reconnectAttempts: [String: Int] = [:]
    private var pingTimer: Timer?
    private static let tickerDecoder = JSONDecoder()
    /// Ephemeral session avoids on-disk URLCache/cookie SQLite overhead for live market data.
    private let urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    private let logger = Logger(subsystem: AppConfiguration.Logging.subsystem, category: "WebSocketManager")

    init() {
        // Fetch prices and open one socket for every supported symbol.
        Task { @MainActor in
            await fetchPrices(for: selectedSymbols)
            connectWebSockets()
        }
        startPingTimer()
    }

    func fetchPrices(for symbols: [String]) async {
        logger.info("Fetching prices for \(symbols.count) symbols")
        await withTaskGroup(of: Void.self) { group in
            for symbol in symbols {
                group.addTask { await self.fetchPrice(for: symbol) }
            }
        }
    }

    /// Refreshes both UTC trading-day statistics and chart points for every supported coin.
    func fetchAllPrices() async {
        await fetchPrices(for: availableSymbols)
    }

    private func fetchPrice(for symbol: String) async {
        async let ticker: Void = fetchTradingDayTicker(for: symbol)
        async let chart: Void = fetchAndStoreDayChart(for: symbol)
        _ = await (ticker, chart)
    }

    private func fetchTradingDayTicker(for symbol: String) async {
        guard let tickerURL = URL(
            string: "\(AppConfiguration.API.binanceBaseURL)/ticker/tradingDay?symbol=\(symbol.uppercased())&timeZone=0"
        ) else {
            logger.error("Invalid URL for symbol: \(symbol)")
            return
        }

        do {
            let (tickerData, _) = try await urlSession.data(from: tickerURL)
            let ticker = try Self.tickerDecoder.decode(TradingDayTicker.self, from: tickerData)

            // Already back on the main actor after the await. No notification here (F9):
            // the status bar reads state via its timer, and the menu refreshes explicitly
            // after its on-open fetch batch — posting per symbol caused redundant refreshes.
            // The socket owns last price. REST lastPrice only seeds a hole or a
            // socket-less coin — overwriting a live print made the price twitch on open.
            if WebSocketPlan.restShouldWritePrice(
                hasPrice: prices[symbol] != nil,
                hasLiveSocket: webSocketTasks[symbol] != nil
            ) {
                if let numeric = Double(ticker.lastPrice), numeric.isFinite {
                    prices[symbol] = PriceFormatter.price(from: numeric)
                    rawPrices[symbol] = numeric
                } else {
                    prices[symbol] = PriceFormatter.placeholder
                }
                priceTimes[symbol] = Date()
            }
            if let openPrice = ticker.openPrice {
                openPrices[symbol] = openPrice
                if let openNumeric = Double(openPrice), openNumeric.isFinite, openNumeric > 0 {
                    openPriceValues[symbol] = openNumeric
                }
            }
            priceChanges[symbol] = ticker.priceChangePercent
            if let pct = PriceFormatter.percentValue(ticker.priceChangePercent) {
                priceChangeValues[symbol] = pct
            } else {
                priceChangeValues.removeValue(forKey: symbol)
            }
        } catch {
            logger.error("Failed to fetch UTC trading-day ticker for \(symbol): \(error.localizedDescription)")
        }
    }

    private func fetchAndStoreDayChart(for symbol: String) async {
        unavailableDayCharts.remove(symbol)
        do {
            let points = try await fetchDayChart(for: symbol, now: Date())
            dayChartPoints[symbol] = points
            dayChartCloses[symbol] = points.map(\.close)
        } catch {
            if dayChartPoints[symbol] == nil {
                unavailableDayCharts.insert(symbol)
            }
            logger.error("Failed to fetch UTC day chart for \(symbol): \(error.localizedDescription)")
        }
    }

    private func fetchDayChart(for symbol: String, now: Date) async throws -> [DayChartPoint] {
        var components = URLComponents(string: "\(AppConfiguration.API.binanceBaseURL)/klines")
        components?.queryItems = [
            URLQueryItem(name: "symbol", value: symbol.uppercased()),
            URLQueryItem(name: "interval", value: "5m"),
            URLQueryItem(name: "startTime", value: String(DayChartData.utcDayStartMilliseconds(for: now))),
            URLQueryItem(name: "endTime", value: String(Int64(now.timeIntervalSince1970 * 1_000))),
            URLQueryItem(name: "timeZone", value: "0"),
            URLQueryItem(name: "limit", value: "288"),
        ]
        guard let url = components?.url else { throw WebSocketError.invalidURL }

        let (data, _) = try await urlSession.data(from: url)
        guard let points = DayChartData.points(from: data) else {
            throw WebSocketError.networkError(
                NSError(domain: AppConfiguration.Logging.subsystem, code: 1)
            )
        }
        return points
    }

    func connectWebSockets() {
        let active = Set(webSocketTasks.keys)
        for symbol in WebSocketPlan.symbolsToDisconnect(selected: selectedSymbols, active: active) {
            disconnectWebSocket(for: symbol)
        }
        // F3: a symbol that failed (already removed from `active`) and was then deselected
        // during its reconnect backoff would otherwise keep stale .error state and a leaked
        // reconnect-attempt counter, since the disconnect path above never sees it.
        let tracked = Set(connectionStates.keys).union(reconnectAttempts.keys)
        for symbol in WebSocketPlan.symbolsToForget(selected: selectedSymbols, tracked: tracked, active: active) {
            connectionStates.removeValue(forKey: symbol)
            reconnectAttempts.removeValue(forKey: symbol)
        }
        for symbol in WebSocketPlan.symbolsToConnect(selected: selectedSymbols, active: active) {
            connectWebSocket(for: symbol)
        }
    }

    private func connectWebSocket(for symbol: String) {
        guard let url = URL(string: "\(AppConfiguration.API.binanceWebSocketURL)/\(symbol)@miniTicker") else {
            logger.error("Invalid WebSocket URL for symbol: \(symbol)")
            updateConnectionState(for: symbol, state: .error(.invalidURL))
            return
        }

        updateConnectionState(for: symbol, state: .connecting)

        let task = urlSession.webSocketTask(with: url)
        webSocketTasks[symbol] = task

        task.resume()
        receiveMessage(for: symbol)
    }

    private func receiveMessage(for symbol: String) {
        guard let task = webSocketTasks[symbol] else { return }

        // The completion runs on URLSession's background queue. Parse the JSON string off
        // the main actor before hopping back to update shared state (F1).
        task.receive { [weak self] result in
            let parsedPrice: (raw: String, numeric: Double?, formatted: String)?
            if case .success(.string(let text)) = result,
               let priceStr = TickerMessage.price(fromJSON: text) {
                if let numeric = Double(priceStr), numeric.isFinite {
                    parsedPrice = (priceStr, numeric, PriceFormatter.price(from: numeric))
                } else {
                    parsedPrice = (priceStr, nil, PriceFormatter.placeholder)
                }
            } else {
                parsedPrice = nil
            }
            Task { @MainActor in
                self?.handleReceive(result, parsedPrice: parsedPrice, for: symbol, task: task)
            }
        }
    }

    private func handleReceive(
        _ result: Result<URLSessionWebSocketTask.Message, Error>,
        parsedPrice: (raw: String, numeric: Double?, formatted: String)?,
        for symbol: String,
        task: URLSessionWebSocketTask
    ) {
        // Ignore a callback for a deselected symbol (the cancel path), or one from a socket
        // already replaced by a healthy reconnect — identity, not mere presence (run3 F1/F2).
        guard selectedSymbols.contains(symbol),
              WebSocketPlan.isCurrentSocket(task, current: webSocketTasks[symbol]) else { return }

        switch result {
        case .success(let message):
            markConnectedIfConnecting(symbol)
            if case .string = message {
                if let parsedPrice {
                    applyIncomingPrice(
                        formatted: parsedPrice.formatted,
                        numeric: parsedPrice.numeric,
                        for: symbol
                    )
                } else {
                    logger.error("Failed to parse WebSocket data for \(symbol)")
                }
            }
            receiveMessage(for: symbol) // Continue listening

        case .failure(let error):
            handleConnectionFailure(error, for: symbol, task: task)
        }
    }

    // F1: a half-open connection delivers neither data nor a `.failure`, so the receive
    // loop alone can't detect it. Periodically ping every active socket; a ping error means
    // the connection is dead — tear it down and reconnect (with backoff).
    private func startPingTimer() {
        let timer = Timer.scheduledTimer(withTimeInterval: AppConfiguration.WebSocket.pingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pingActiveSockets()
            }
        }
        timer.tolerance = 5.0
        pingTimer = timer
    }

    private func pingActiveSockets() {
        for (symbol, task) in webSocketTasks {
            task.sendPing { [weak self] error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        self.handleConnectionFailure(error, for: symbol, task: task)
                    } else if WebSocketPlan.isCurrentSocket(task, current: self.webSocketTasks[symbol]) {
                        // F2: a healthy pong proves the socket is live even before the first
                        // trade prints, so promote a still-connecting socket to .connected.
                        self.markConnectedIfConnecting(symbol)
                    }
                }
            }
        }
    }

    /// Promotes a `.connecting` socket to `.connected` on a liveness signal (received message
    /// or successful ping) and resets the backoff. No-op for any other state (F2).
    /// Immediately retries any selected symbol that is currently down and waiting on
    /// reconnect backoff — called when the user opens the panel so recovered networks
    /// resume live ticks right away instead of sitting behind `NO FEED` for up to 60s.
    func retryFailedWebSockets() {
        for symbol in selectedSymbols where webSocketTasks[symbol] == nil {
            switch connectionStates[symbol] {
            case .error, .disconnected:
                reconnectAttempts[symbol] = 0
                connectWebSocket(for: symbol)
            case .connecting, .connected, .none:
                break
            }
        }
    }

    private func markConnectedIfConnecting(_ symbol: String) {
        guard WebSocketPlan.shouldPromoteToConnected(from: connectionStates[symbol]) else { return }
        failedSinceLastConnect.remove(symbol)
        updateConnectionState(for: symbol, state: .connected)
        reconnectAttempts[symbol] = 0
    }

    /// Single failure path for both receive errors and failed keepalive pings. Acts only if
    /// `task` is still the current socket for `symbol`, so a stale callback from a socket
    /// already replaced by a reconnect can't tear down the healthy one (run3 F1/F2/F4).
    private func handleConnectionFailure(_ error: Error, for symbol: String, task: URLSessionWebSocketTask) {
        guard WebSocketPlan.isCurrentSocket(task, current: webSocketTasks[symbol]) else { return }
        logger.error("WebSocket failure for \(symbol): \(error.localizedDescription)")
        task.cancel(with: .goingAway, reason: nil)
        webSocketTasks.removeValue(forKey: symbol)
        failedSinceLastConnect.insert(symbol)
        updateConnectionState(for: symbol, state: .error(.networkError(error)))
        scheduleReconnect(for: symbol)
    }

    private func scheduleReconnect(for symbol: String) {
        let attempt = reconnectAttempts[symbol, default: 0]
        reconnectAttempts[symbol] = attempt + 1
        let delay = BackoffPolicy.delay(attempt: attempt) // F2: exponential backoff, capped
        Task { @MainActor [weak self] in // F5: don't pin the manager past the delay
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self else { return }
            // F2/F4: reconnect only if still selected and nothing reconnected meanwhile.
            guard WebSocketPlan.shouldReconnect(symbol, selected: self.selectedSymbols, active: Set(self.webSocketTasks.keys)) else { return }
            self.connectWebSocket(for: symbol)
        }
    }

    private func applyIncomingPrice(formatted: String, numeric: Double?, for symbol: String) {
        guard selectedSymbols.contains(symbol) else { return }

        prices[symbol] = formatted
        if let numeric {
            rawPrices[symbol] = numeric
            if let openValue = openPriceValues[symbol],
               let liveChange = PriceFormatter.changePercentValue(current: numeric, open: openValue) {
                priceChangeValues[symbol] = liveChange
            }
        }
        priceTimes[symbol] = Date()
    }

    private func updateConnectionState(for symbol: String, state: ConnectionState) {
        connectionStates[symbol] = state
        if isPanelVisible { // F7: closed panel reads state via the 1 Hz status-bar timer instead
            NotificationCenter.default.post(name: .connectionStateChanged, object: nil)
        }
    }

    /// After sleep every socket is suspect: a connection that died while the Mac slept
    /// still reads `.connected` until the next keepalive ping fails, and until then its
    /// frozen price would pass for live. Drop them all and start fresh — and refetch the
    /// day, which may have rolled over while asleep.
    func reconnectAll() {
        logger.info("Reconnecting all WebSockets")
        for (symbol, task) in webSocketTasks {
            // Removed before the new socket opens, so this task's cancellation callback
            // fails the current-socket check and is ignored.
            task.cancel(with: .goingAway, reason: nil)
            webSocketTasks.removeValue(forKey: symbol)
        }
        reconnectAttempts.removeAll()
        connectWebSockets()
        Task { await fetchAllPrices() }
    }

    func disconnectWebSockets() {
        logger.info("Disconnecting all WebSockets")
        pingTimer?.invalidate()
        webSocketTasks.keys.forEach { disconnectWebSocket(for: $0) }
    }

    private func disconnectWebSocket(for symbol: String) {
        guard let task = webSocketTasks[symbol] else { return }

        task.cancel(with: .goingAway, reason: nil)
        webSocketTasks.removeValue(forKey: symbol)
        reconnectAttempts.removeValue(forKey: symbol)
        failedSinceLastConnect.remove(symbol)
        updateConnectionState(for: symbol, state: .disconnected)
    }

    func isConnected(for symbol: String) -> Bool {
        if case .connected = connectionStates[symbol] { return true }
        return false
    }
}
