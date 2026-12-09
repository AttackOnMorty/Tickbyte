import XCTest
@testable import TickbyteCore

final class DayChartDataTests: XCTestCase {
    func testDecodesBinanceTradingDayTickerFields() throws {
        let data = Data(#"""
        {
          "symbol": "BTCUSDT",
          "priceChange": "-140.59",
          "priceChangePercent": "-0.219",
          "lastPrice": "63999.41",
          "openTime": 1784937600000
        }
        """#.utf8)

        let ticker = try JSONDecoder().decode(TradingDayTicker.self, from: data)
        XCTAssertEqual(ticker.lastPrice, "63999.41")
        XCTAssertEqual(ticker.priceChangePercent, "-0.219")
        XCTAssertNil(ticker.openPrice)
    }

    func testDecodesOpenPriceWhenPresent() throws {
        let data = Data(#"""
        {
          "symbol": "BTCUSDT",
          "priceChangePercent": "2.303",
          "openPrice": "46428.48",
          "lastPrice": "47497.73"
        }
        """#.utf8)

        let ticker = try JSONDecoder().decode(TradingDayTicker.self, from: data)
        XCTAssertEqual(ticker.openPrice, "46428.48")
    }

    func testParsesOpenTimeAndCloseFromBinanceKlines() {
        let data = Data(#"""
        [
          [1721865600000, "65000", "65100", "64900", "65050.25", "12", 1721865899999, "0", 1, "0", "0", "0"],
          [1721865900000, "65050", "65200", "65000", "65180.50", "10", 1721866199999, "0", 1, "0", "0", "0"]
        ]
        """#.utf8)

        XCTAssertEqual(
            DayChartData.points(from: data),
            [
                DayChartPoint(openTime: 1_721_865_600_000, close: 65_050.25),
                DayChartPoint(openTime: 1_721_865_900_000, close: 65_180.50),
            ]
        )
    }

    func testRejectsMalformedOrNonFiniteClose() {
        XCTAssertNil(DayChartData.points(from: Data(#"[[1,"0","0","0","bad"]]"#.utf8)))
        XCTAssertNil(DayChartData.points(from: Data(#"[[1,"0","0","0","NaN"]]"#.utf8)))
        XCTAssertNil(DayChartData.points(from: Data("not json".utf8)))
    }

    func testUTCTradingDayAlwaysStartsAtMidnightUTC() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let timestamps: [TimeInterval] = [
            0, 1, 86_399, 86_400, -1, -86_400, -86_401,
            1_721_916_123, 1_709_164_800, 1_709_251_199, 1_796_626_407
        ]
        for ts in timestamps {
            let date = Date(timeIntervalSince1970: ts)
            let expected = Int64(calendar.startOfDay(for: date).timeIntervalSince1970 * 1_000)
            XCTAssertEqual(DayChartData.utcDayStartMilliseconds(for: date), expected, "Mismatch for \(ts)")
        }
    }

    func testParsesEmptyKlineArray() {
        XCTAssertEqual(DayChartData.points(from: Data("[]".utf8)), [])
    }

    func testRejectsTruncatedOrTrailingGarbageKlines() {
        XCTAssertNil(DayChartData.points(from: Data(#"[[1,"0","0","0"]]"#.utf8)))
        XCTAssertNil(DayChartData.points(from: Data(#"[[1,"0","0","0","100"]] trailing"#.utf8)))
    }

    func testSeriesPrependsOpenAndAppendsLivePrice() {
        XCTAssertEqual(
            DayChartData.series(closes: [65_100, 65_200], openPrice: "65000", livePrice: 65_350),
            [65_000, 65_100, 65_200, 65_350]
        )
        XCTAssertEqual(
            DayChartData.series(closes: [], openPrice: nil, livePrice: 65_350),
            []
        )
    }
}
