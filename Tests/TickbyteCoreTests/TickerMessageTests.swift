import XCTest
@testable import TickbyteCore

/// Decoding only the last price from a @miniTicker message (F8), instead of parsing every
/// key into a boxed dictionary per message.
final class TickerMessageTests: XCTestCase {

    func testExtractsTheLastPriceIgnoringOtherFields() {
        let json = #"{"e":"24hrMiniTicker","E":1,"s":"BTCUSDT","c":"44688.32","o":"44494.00","h":"44997.69","l":"40832.87","v":"92738.5","q":"1"}"#
        XCTAssertEqual(TickerMessage.price(fromJSON: json), "44688.32")
    }

    func testReturnsNilWhenPriceMissing() {
        XCTAssertNil(TickerMessage.price(fromJSON: #"{"e":"24hrMiniTicker","s":"BTCUSDT","o":"1"}"#))
    }

    func testReturnsNilForMalformedJSON() {
        XCTAssertNil(TickerMessage.price(fromJSON: "not json"))
        XCTAssertNil(TickerMessage.price(fromJSON: ""))
        XCTAssertNil(TickerMessage.price(fromJSON: #"{"c": 12345}"#))
        XCTAssertNil(TickerMessage.price(fromJSON: #"{"nested":{"c":"999"}}"#))
    }

    func testHandlesWhitespaceAndEscapedStrings() {
        XCTAssertEqual(TickerMessage.price(fromJSON: #" { "s" : "BTCUSDT" , "c" : "68420.12" } "#), "68420.12")
        XCTAssertEqual(TickerMessage.price(fromJSON: #"{"c":"\u00368420"}"#), "68420")
    }
}
