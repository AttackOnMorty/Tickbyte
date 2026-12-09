import XCTest
@testable import TickbyteCore

final class SymbolCatalogTests: XCTestCase {

    func testKeepsSupportedSymbolsInOrder() {
        XCTAssertEqual(SymbolCatalog.validSymbols(from: ["ethusdt", "btcusdt"]), ["ethusdt", "btcusdt"])
    }

    func testDropsUnsupportedAndInjectionInput() {
        // The symbol is interpolated unescaped into the WebSocket path — anything not on
        // the whitelist must be dropped outright, not merely sanitized.
        XCTAssertEqual(SymbolCatalog.validSymbols(from: ["../evil@trade", "btcusdt"]), ["btcusdt"])
        XCTAssertEqual(SymbolCatalog.validSymbols(from: ["solusdt", "ethusdt"]), ["ethusdt"])
    }

    func testRejectsOffCaseSymbols() {
        XCTAssertEqual(SymbolCatalog.validSymbols(from: ["BTCUSDT"]), [])
    }

    func testDropsDuplicates() {
        XCTAssertEqual(SymbolCatalog.validSymbols(from: ["btcusdt", "ethusdt", "btcusdt"]), ["btcusdt", "ethusdt"])
    }

    func testEmptyStaysEmpty() {
        XCTAssertEqual(SymbolCatalog.validSymbols(from: []), [])
    }

    func testDisplayCodeStripsQuoteAndUppercases() {
        XCTAssertEqual(SymbolCatalog.displayCode(for: "btcusdt"), "BTC")
        XCTAssertEqual(SymbolCatalog.displayCode(for: "ethusdt"), "ETH")
    }

    func testQuoteCodeExtractsUsdt() {
        XCTAssertEqual(SymbolCatalog.quoteCode(for: "btcusdt"), "USDT")
        XCTAssertEqual(SymbolCatalog.quoteCode(for: "ethusdt"), "USDT")
        XCTAssertNil(SymbolCatalog.quoteCode(for: "btceur"))
    }

    func testMenuBarDisplayResolvesPersistedSymbolsSafely() {
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: nil), .all)
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: []), .all)
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: ["btcusdt"]), .btc)
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: ["ethusdt"]), .eth)
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: ["btcusdt", "ethusdt"]), .all)
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: ["../evil@trade", "ethusdt"]), .eth)
        XCTAssertEqual(MenuBarDisplay.from(rawSymbols: ["../evil@trade"]), .all)
    }

    func testMenuBarDisplayMapsToExpectedSymbols() {
        XCTAssertEqual(MenuBarDisplay.allCases, [.all, .btc, .eth])
        XCTAssertEqual(MenuBarDisplay.btc.symbols, ["btcusdt"])
        XCTAssertEqual(MenuBarDisplay.eth.symbols, ["ethusdt"])
        XCTAssertEqual(MenuBarDisplay.all.symbols, SymbolCatalog.supported)
    }
}
