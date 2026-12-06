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

    func testUpIsRedAndDownIsGreen() {
        XCTAssertEqual(PanelText.changeColorRole(.up), .red)
        XCTAssertEqual(PanelText.changeColorRole(.down), .green)
        XCTAssertEqual(PanelText.changeColorRole(.flat), .pencil)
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
}
