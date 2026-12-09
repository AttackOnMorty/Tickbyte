import CoreGraphics
import XCTest
@testable import TickbyteCore

final class InkTests: XCTestCase {

    // MARK: randomness

    func testTheSameSeedDrawsTheSameSequence() {
        var a = SeededRandom(seed: "btcusdt")
        var b = SeededRandom(seed: "btcusdt")
        XCTAssertEqual((0..<8).map { _ in a.next() }, (0..<8).map { _ in b.next() })
    }

    func testDifferentSeedsDiverge() {
        var a = SeededRandom(seed: "btcusdt")
        var b = SeededRandom(seed: "ethusdt")
        XCTAssertNotEqual((0..<8).map { _ in a.next() }, (0..<8).map { _ in b.next() })
    }

    func testValuesStayInTheUnitInterval() {
        var random = SeededRandom(seed: "range")
        for _ in 0..<1_000 {
            let value = random.next()
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThan(value, 1)
        }
    }

    func testNoiseStaysWithinPlusMinusOne() {
        var random = SeededRandom(seed: "noise")
        let noise = Noise1D(length: 300, period: 22, random: &random)
        for s in stride(from: CGFloat(0), through: 300, by: 0.5) {
            XCTAssertLessThanOrEqual(abs(noise.value(at: s)), 1)
        }
    }

    // MARK: lines

    func testResampleKeepsBothEnds() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 7)]
        let dense = Ink.resample(line, step: 1)
        XCTAssertEqual(dense.first, line.first)
        XCTAssertEqual(dense.last, line.last)
        XCTAssertEqual(Ink.length(of: dense), 17, accuracy: 0.01)
    }

    func testWobbleIsRepeatableAndStaysNearTheLine() {
        let line = [CGPoint(x: 0, y: 20), CGPoint(x: 260, y: 20)]
        let random = SeededRandom(seed: "line")
        let first = Ink.wobble(line, hand: .felt, random: random)
        XCTAssertEqual(first, Ink.wobble(line, hand: .felt, random: random))
        // Felt drifts by its amplitude, scaled by at most 1.4 and the mid band's 1.3.
        for point in first {
            XCTAssertLessThanOrEqual(abs(point.y - 20), Ink.Hand.felt.amplitude * 1.4 * 1.3 + 0.001)
        }
        XCTAssertTrue(first.contains { $0.y != 20 }, "a hand-drawn line should not be ruler-straight")
    }

    func testDashesAlternateOnAndOff() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]
        let dashes = Ink.dashes(along: line, on: 9, off: 6)
        XCTAssertEqual(dashes.count, 7) // 0, 15, 30, … 90
        for dash in dashes {
            XCTAssertLessThanOrEqual(Ink.length(of: dash), 9.01)
        }
    }

    func testPenBoxClosesPastItsStart() {
        let box = Ink.penBox(CGRect(x: 0, y: 0, width: 60, height: 28), radius: 2.5, random: SeededRandom(seed: "quit"))
        let start = box[0]
        XCTAssertEqual(start.y, 0, accuracy: 0.001, "the stroke begins on the top edge")
        XCTAssertGreaterThan(box[box.count - 1].x, start.x, "and runs on past where it began")
    }

    // MARK: paper

    func testTornSheetStaysInsideItsRectangle() {
        let size = CGSize(width: 320, height: 420)
        let outline = Paper.outline(size: size, tornTop: true, random: SeededRandom(seed: "tickbyte"))
        for point in outline {
            XCTAssertTrue((0...size.width).contains(point.x) && (0...size.height).contains(point.y))
        }
    }

    func testTheTornTopBitesDeeperThanACutSide() {
        let size = CGSize(width: 320, height: 420)
        let outline = Paper.outline(size: size, tornTop: true, random: SeededRandom(seed: "tickbyte"))
        let topDepth = outline.filter { $0.x > 20 && $0.x < 300 && $0.y < 20 }.map(\.y).max() ?? 0
        let leftDepth = outline.filter { $0.y > 40 && $0.y < 380 && $0.x < 20 }.map(\.x).max() ?? 0
        XCTAssertGreaterThan(topDepth, leftDepth)
    }

    func testTapeIsAClosedStripWithinItsSize() {
        let size = CGSize(width: 70, height: 20)
        let tape = Paper.tape(size: size, random: SeededRandom(seed: "tape"))
        XCTAssertGreaterThan(tape.count, 4)
        for point in tape {
            XCTAssertTrue((-3...size.width + 3).contains(point.x) && (0...size.height).contains(point.y))
        }
    }

    // MARK: sparkline

    func testMovesAreMeasuredFromTheFirstClose() {
        XCTAssertEqual(Sparkline.percentMoves([100, 101, 99]), [0, 1, -1])
    }

    func testAnUnusableOpenMovesNothing() {
        XCTAssertTrue(Sparkline.percentMoves([0, 5]).isEmpty)
        XCTAssertTrue(Sparkline.percentMoves([]).isEmpty)
    }

    func testAQuietDayIsWidenedToTheMinimumSpanAroundItsMiddle() {
        // -0.2% … +0.4%: midpoint +0.1%, widened to 2 points.
        let scale = Sparkline.scale(for: [[100, 99.8, 100.4]])
        XCTAssertEqual(scale?.low ?? .nan, -0.9, accuracy: 1e-9)
        XCTAssertEqual(scale?.high ?? .nan, 1.1, accuracy: 1e-9)
    }

    func testABigDayKeepsItsOwnRange() {
        let scale = Sparkline.scale(for: [[100, 97, 104]])
        XCTAssertEqual(scale, Sparkline.Scale(low: -3, high: 4))
    }

    func testEveryCoinSharesOneScale() {
        let scale = Sparkline.scale(for: [[100, 100.5], [2_000, 1_900, 2_060]])
        XCTAssertEqual(scale?.low ?? .nan, -5, accuracy: 1e-9)
        XCTAssertEqual(scale?.high ?? .nan, 3, accuracy: 1e-9)
    }

    func testNoLineMeansNoScale() {
        XCTAssertNil(Sparkline.scale(for: [[], [100]]))
        XCTAssertNil(Sparkline.sharedSpan(for: [[], [100]]))
    }

    func testSharedSpanMatchesWidestCoinAndCentersEachCoinIndependently() {
        // Coin A rises +2%, Coin B falls -1%: shared span is 2% (also minimumSpan),
        // and each coin centers around its own midpoint rather than pushing Coin B to the bottom.
        let up = [100.0, 102.0]
        let down = [100.0, 99.0]
        let span = Sparkline.sharedSpan(for: [up, down])
        XCTAssertEqual(span ?? .nan, 2.0, accuracy: 1e-9)

        let upScale = Sparkline.scale(for: up, sharedSpan: span!)
        let downScale = Sparkline.scale(for: down, sharedSpan: span!)
        XCTAssertEqual(upScale?.low ?? .nan, 0.0, accuracy: 1e-9)
        XCTAssertEqual(upScale?.high ?? .nan, 2.0, accuracy: 1e-9)
        XCTAssertEqual(downScale?.low ?? .nan, -1.5, accuracy: 1e-9)
        XCTAssertEqual(downScale?.high ?? .nan, 0.5, accuracy: 1e-9)
    }

    func testPointsSitOnTheSharedScaleHigherAtTheTop() {
        let rect = CGRect(x: 4, y: 6, width: 260, height: 60)
        let scale = Sparkline.Scale(low: -2, high: 2)
        let points = Sparkline.points(values: [100, 102, 98], scale: scale, in: rect)
        XCTAssertEqual(points.map(\.x), [rect.minX, rect.midX, rect.maxX])
        XCTAssertEqual(points[0].y, rect.midY, "the open sits at 0%, mid-scale")
        XCTAssertEqual(points[1].y, rect.minY, "+2% on the top edge of a flipped view")
        XCTAssertEqual(points[2].y, rect.maxY, "-2% on the bottom")
    }

    func testAQuietLineStaysNearItsOpen() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 60)
        let quiet = [100, 100.01, 99.99]
        let points = Sparkline.points(values: quiet, scale: Sparkline.scale(for: [quiet])!, in: rect)
        for point in points {
            XCTAssertEqual(point.y, rect.midY, accuracy: 0.5, "a 0.01% wiggle must not fill the chart")
        }
    }

    func testFewerThanTwoClosesMakeNoLine() {
        XCTAssertTrue(Sparkline.points(values: [5], scale: Sparkline.Scale(low: -1, high: 1), in: .zero).isEmpty)
    }

    func testSmoothingPassesThroughEveryClose() {
        let samples = [CGPoint(x: 0, y: 10), CGPoint(x: 10, y: 2), CGPoint(x: 20, y: 8), CGPoint(x: 30, y: 4)]
        let curve = Sparkline.smooth(samples, subdivisions: 3)
        XCTAssertEqual(curve.count, 10)
        for (index, sample) in samples.enumerated() {
            XCTAssertEqual(curve[index * 3].x, sample.x, accuracy: 0.0001)
            XCTAssertEqual(curve[index * 3].y, sample.y, accuracy: 0.0001)
        }
    }

    func testSmoothingNeverOvershootsTheRangeOfTheCloses() {
        let samples = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 10), CGPoint(x: 30, y: 0)]
        for point in Sparkline.smooth(samples, subdivisions: 8) {
            XCTAssertTrue((0...10).contains(point.y), "\(point) invents a print outside the day's range")
        }
    }
}
