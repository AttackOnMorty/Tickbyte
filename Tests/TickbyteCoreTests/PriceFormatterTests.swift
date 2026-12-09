import XCTest
@testable import TickbyteCore

final class PriceFormatterTests: XCTestCase {

    // MARK: price — magnitude buckets (F7/F16 single source)

    func testPriceAtOrAbove1000HasNoDecimalsAndGrouping() {
        XCTAssertEqual(PriceFormatter.price("68000.4"), "68,000")
        XCTAssertEqual(PriceFormatter.price("1500"), "1,500")
    }

    func testPriceBetween1And1000HasTwoDecimals() {
        XCTAssertEqual(PriceFormatter.price("42.5"), "42.50")
        XCTAssertEqual(PriceFormatter.price("3"), "3.00")
    }

    func testPriceBelow1HasFourDecimals() {
        XCTAssertEqual(PriceFormatter.price("0.5"), "0.5000")
        XCTAssertEqual(PriceFormatter.price("0.1234"), "0.1234")
    }

    func testPriceBucketsOnMagnitudeNotSignedValue() {
        // Bucketing must key off |value|, not the signed value, so a large negative
        // gets whole-dollar formatting (not the < 1 four-decimal bucket) (F4).
        XCTAssertEqual(PriceFormatter.price("-2000"), "-2,000")
        XCTAssertEqual(PriceFormatter.price("-5"), "-5.00")
        XCTAssertEqual(PriceFormatter.price("-0.5"), "-0.5000")
    }

    // MARK: price — unparseable -> placeholder (F11, not the raw string)

    func testPriceUnparseableReturnsPlaceholderNotRawString() {
        XCTAssertEqual(PriceFormatter.price("not-a-number"), PriceFormatter.placeholder)
        XCTAssertEqual(PriceFormatter.price(""), PriceFormatter.placeholder)
    }

    func testPlaceholderIsNotInjectionOfRemoteText() {
        // A hostile feed value must never appear verbatim in the UI.
        XCTAssertEqual(PriceFormatter.price("<script>"), PriceFormatter.placeholder)
    }

    // MARK: price/percent — non-finite feed values -> placeholder (F1)

    func testPriceNonFiniteReturnsPlaceholder() {
        // Double("inf"/"nan"/"1e400") parses successfully to a non-finite value;
        // it must not render as "+∞"/"NaN" in the UI.
        XCTAssertEqual(PriceFormatter.price("inf"), PriceFormatter.placeholder)
        XCTAssertEqual(PriceFormatter.price("Infinity"), PriceFormatter.placeholder)
        XCTAssertEqual(PriceFormatter.price("-inf"), PriceFormatter.placeholder)
        XCTAssertEqual(PriceFormatter.price("nan"), PriceFormatter.placeholder)
        XCTAssertEqual(PriceFormatter.price("1e400"), PriceFormatter.placeholder)
    }

    func testPercentNonFiniteReturnsPlaceholder() {
        XCTAssertEqual(PriceFormatter.percent("inf"), PriceFormatter.placeholder)
        XCTAssertEqual(PriceFormatter.percent("nan"), PriceFormatter.placeholder)
    }

    func testPercentValueNilWhenNonFinite() {
        // The colour decision must not receive NaN (NaN >= 0 is false -> spurious red).
        XCTAssertNil(PriceFormatter.percentValue("nan"))
        XCTAssertNil(PriceFormatter.percentValue("inf"))
    }

    // MARK: percent — signed, two decimals, trailing % (F16 single source)

    func testPercentIsSignedTwoDecimalsWithPercentSign() {
        XCTAssertEqual(PriceFormatter.percent("2.5"), "+2.50%")
        XCTAssertEqual(PriceFormatter.percent("-1.23"), "-1.23%")
        XCTAssertEqual(PriceFormatter.percent("0"), "+0.00%")
    }

    func testPercentUnparseableReturnsPlaceholder() {
        XCTAssertEqual(PriceFormatter.percent("xyz"), PriceFormatter.placeholder)
    }

    // MARK: percentValue — numeric for colouring, parsed from the RAW number (no round-trip)

    func testPercentValueParsesRawNumber() {
        XCTAssertEqual(PriceFormatter.percentValue("2.5"), 2.5)
        XCTAssertEqual(PriceFormatter.percentValue("-1"), -1)
    }

    func testPercentValueNilWhenUnparseable() {
        XCTAssertNil(PriceFormatter.percentValue("xyz"))
    }

    // MARK: changePercent — live UTC-day change calculation

    func testChangePercentComputesDeltaFromOpen() {
        let up = PriceFormatter.changePercent(current: "102.5", open: "100")
        XCTAssertEqual(PriceFormatter.percent(up ?? ""), "+2.50%")

        let down = PriceFormatter.changePercent(current: "98.8", open: "100")
        XCTAssertEqual(PriceFormatter.percent(down ?? ""), "-1.20%")

        let flat = PriceFormatter.changePercent(current: "100", open: "100")
        XCTAssertEqual(PriceFormatter.percent(flat ?? ""), "+0.00%")
    }

    func testChangePercentRejectsInvalidOrNonPositiveOpen() {
        XCTAssertNil(PriceFormatter.changePercent(current: "100", open: "0"))
        XCTAssertNil(PriceFormatter.changePercent(current: "100", open: "-5"))
        XCTAssertNil(PriceFormatter.changePercent(current: "nan", open: "100"))
        XCTAssertNil(PriceFormatter.changePercent(current: "100", open: "inf"))
    }

    // MARK: zero-ICU equivalence against Foundation NumberFormatter & String(format:)

    func testFastPriceMatchesNumberFormatterAcrossEdgeCases() {
        func referenceFormatter(fractionDigits: Int) -> NumberFormatter {
            let f = NumberFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.numberStyle = .decimal
            f.usesGroupingSeparator = true
            f.groupingSeparator = ","
            f.minimumFractionDigits = fractionDigits
            f.maximumFractionDigits = fractionDigits
            return f
        }
        let whole = referenceFormatter(fractionDigits: 0)
        let two = referenceFormatter(fractionDigits: 2)
        let four = referenceFormatter(fractionDigits: 4)

        let samples: [Double] = [
            0, 0.00001, 0.1234, 0.99994, 0.99999,
            1, 42.5, 999.99, 999.994, 999.999, -999.999,
            1000, 1000.4, 1000.5, 1001.5, 2518.4, 68420.5, 100_000, 1_234_567.8,
            -2000, -5, -0.5, -68420.6
        ]
        for value in samples {
            let ref: NumberFormatter
            switch abs(value) {
            case 1000...: ref = whole
            case 1..<1000: ref = two
            default: ref = four
            }
            let expected = ref.string(from: NSNumber(value: value))!
            let actual = PriceFormatter.price(from: value)
            XCTAssertEqual(actual, expected, "Mismatch for price \(value)")
        }
        // Negative zero normalises cleanly to unsigned zero in the UI.
        XCTAssertEqual(PriceFormatter.price(from: -0.0), "0.0000")
    }

    func testFastPercentMatchesStringFormatAcrossEdgeCases() {
        let samples: [Double] = [
            0, 0.001, -0.001, 1.75, -0.87, -12.34, 99.999, -99.999, 1234.56
        ]
        for value in samples {
            let expected = String(format: "%+.2f%%", value)
            let actual = PriceFormatter.percent(from: value)
            XCTAssertEqual(actual, expected, "Mismatch for percent \(value)")
        }
    }
}
