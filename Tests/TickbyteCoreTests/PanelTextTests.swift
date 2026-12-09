import XCTest
@testable import TickbyteCore

final class PanelTextTests: XCTestCase {

    // MARK: status

    func testSymbolReportsItsSocketState() {
        XCTAssertEqual(PanelText.status(state: .connected), .live)
        XCTAssertEqual(PanelText.status(state: .connecting), .connecting)
        XCTAssertEqual(PanelText.status(state: .disconnected), .lost)
        XCTAssertEqual(PanelText.status(state: .error(.invalidURL)), .lost)
    }

    func testANeverConnectedSocketIsConnectingNotLost() {
        XCTAssertEqual(PanelText.status(state: nil), .connecting)
    }

    func testBackgroundRetryAfterFailureStaysLostUntilLive() {
        XCTAssertEqual(PanelText.status(state: .connecting, hasFailedBefore: true), .lost)
        XCTAssertEqual(PanelText.status(state: .connected, hasFailedBefore: true), .live)
    }

    func testLiveFeedHasNoTag() {
        XCTAssertNil(PanelText.tag(for: .live, lastTrade: Date()))
    }

    func testConnectingFeedSaysSo() {
        XCTAssertEqual(PanelText.tag(for: .connecting, lastTrade: nil), "CONNECTING")
    }

    func testLostFeedSaysWhenItsLastTradeArrived() {
        let utc = TimeZone(identifier: "UTC")!
        let lastTrade = Date(timeIntervalSince1970: 1_762_266_600) // 2025-11-04 14:30:00 UTC
        XCTAssertEqual(PanelText.tag(for: .lost, lastTrade: lastTrade, timeZone: utc), "LOST · 14:30")
    }

    func testLostFeedWithoutAnyTradeIsJustLost() {
        XCTAssertEqual(PanelText.tag(for: .lost, lastTrade: nil), "LOST")
    }

    // MARK: change

    func testChangeCarriesDirectionInSignAndCase() {
        XCTAssertEqual(PanelText.change(fromRaw: "2.5").text, "+2.50%")
        XCTAssertEqual(PanelText.change(fromRaw: "2.5").direction, .up)
        XCTAssertEqual(PanelText.change(fromRaw: "-1.2").text, "-1.20%")
        XCTAssertEqual(PanelText.change(fromRaw: "-1.2").direction, .down)
    }

    func testZeroChangeCountsAsFlat() {
        XCTAssertEqual(PanelText.change(fromRaw: "0").direction, .flat)
        XCTAssertEqual(PanelText.change(fromRaw: "0").text, "+0.00%")
    }

    func testDefaultSchemeIsGreenUpAndRedDownWithOptionalSwap() {
        XCTAssertEqual(PanelText.ChangeColorScheme.from(rawValue: nil), .greenUp)
        XCTAssertEqual(PanelText.ChangeColorScheme.from(rawValue: "invalid"), .greenUp)
        XCTAssertEqual(PanelText.ChangeColorScheme.from(rawValue: "redUp"), .redUp)
        XCTAssertEqual(PanelText.ChangeColorScheme.greenUp.toggled, .redUp)
        XCTAssertEqual(PanelText.ChangeColorScheme.redUp.toggled, .greenUp)

        XCTAssertEqual(PanelText.changeColorRole(.up), .green)
        XCTAssertEqual(PanelText.changeColorRole(.down), .red)
        XCTAssertEqual(PanelText.changeColorRole(.flat), .pencil)

        XCTAssertEqual(PanelText.changeColorRole(.up, scheme: .redUp), .red)
        XCTAssertEqual(PanelText.changeColorRole(.down, scheme: .redUp), .green)
        XCTAssertEqual(PanelText.changeColorRole(.flat, scheme: .redUp), .pencil)
    }

    func testUnparseableChangeFallsBackToThePlaceholder() {
        let change = PanelText.change(fromRaw: "not a number")
        XCTAssertEqual(change.text, PriceFormatter.placeholder)
        XCTAssertEqual(change.direction, .flat)
    }

    // MARK: chart

    func testEmptyDayIsANewSessionNotALoad() {
        XCTAssertEqual(PanelText.Chart.marks(points: []), .none)
        XCTAssertEqual(PanelText.Chart.open, "OPEN")
    }

    func testSingleCloseIsAPrintWithoutAPath() {
        XCTAssertEqual(PanelText.Chart.marks(points: [65_000]), .dot)
    }

    func testTwoOrMoreClosesAreASparkline() {
        XCTAssertEqual(PanelText.Chart.marks(points: [65_000, 65_100]), .line([65_000, 65_100]))
        XCTAssertEqual(
            PanelText.Chart.marks(points: [1, 2, 3]),
            .line([1, 2, 3])
        )
    }

    // MARK: accessibility

    func testAccessibilityLabelIncludesQuoteCurrencyWhenPriceIsAvailable() {
        XCTAssertEqual(
            PanelText.accessibilityLabel(code: "BTC", quote: "USDT", price: "68,000", changeText: "+2.50%", tag: nil),
            "BTC, 68,000 USDT, +2.50%"
        )
        XCTAssertEqual(
            PanelText.accessibilityLabel(code: "BTC", quote: "USDT", price: PriceFormatter.placeholder, changeText: PriceFormatter.placeholder, tag: "CONNECTING"),
            "BTC, price unavailable, CONNECTING"
        )
    }

    // MARK: number roll

    func testNumberRollIdentifiesChangedDigitsAndDirection() {
        let up = PanelText.NumberRoll.transition(from: "47,824", oldValue: 47_824, to: "47,825", newValue: 47_825)
        XCTAssertEqual(up, PanelText.NumberRoll.Transition(changedIndices: [5], direction: .up))

        let down = PanelText.NumberRoll.transition(from: "47,824", oldValue: 47_824, to: "47,799", newValue: 47_799)
        XCTAssertEqual(down, PanelText.NumberRoll.Transition(changedIndices: [3, 4, 5], direction: .down))
    }

    func testNumberRollSkipsPlaceholderInitialAndLengthChanges() {
        XCTAssertNil(PanelText.NumberRoll.transition(from: "", oldValue: nil, to: "47,824", newValue: 47_824))
        XCTAssertNil(PanelText.NumberRoll.transition(from: PriceFormatter.placeholder, oldValue: nil, to: "47,824", newValue: 47_824))
        XCTAssertNil(PanelText.NumberRoll.transition(from: "999.99", oldValue: 999.99, to: "1,000", newValue: 1_000))
        XCTAssertNil(PanelText.NumberRoll.transition(from: "47,824", oldValue: 47_824, to: "47,824", newValue: 47_824))
    }
}
