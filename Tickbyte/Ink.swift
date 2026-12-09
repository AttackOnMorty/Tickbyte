//
//  Ink.swift
//  Tickbyte
//
//  The geometry behind everything that looks hand-drawn: a seeded random source, smooth
//  1-D noise, and the shapes built from them — a wobbled pen line, dashes, a torn sheet,
//  masking tape, a pen-drawn box and the sparkline curve. A port of the ideas in
//  Looseleaf's ink recipes (`src/lib/ink`), reduced to what the panel draws.
//
//  Pure CoreGraphics value math, no AppKit: the same seed draws the same line on every
//  launch, so the panel never shimmers between redraws, and the shapes are unit-tested.
//

import CoreGraphics
import Foundation

// MARK: - Randomness

/// mulberry32 over an FNV-1a hash of the seed string. Deterministic, so a drawing is a
/// pure function of its seed.
struct SeededRandom {
    let seed: String
    private var state: UInt32

    init(seed: String) {
        self.seed = seed
        var hash: UInt32 = 0x811C_9DC5
        for byte in seed.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        state = hash
    }

    /// A uniform value in `0..<1`.
    mutating func next() -> CGFloat {
        state = state &+ 0x6D2B_79F5
        var t = state
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return CGFloat(t ^ (t >> 14)) / 4_294_967_296
    }

    mutating func range(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        low + (high - low) * next()
    }

    /// An independent stream for one part of a drawing, so adding a part never reshuffles
    /// the others.
    func fork(_ name: String) -> SeededRandom {
        SeededRandom(seed: "\(seed)/\(name)")
    }
}

/// Smooth value noise along one axis: random knots every `period` points, eased between.
/// The low-frequency drift a hand puts into a line.
struct Noise1D {
    private let knots: [CGFloat]
    private let period: CGFloat

    init(length: CGFloat, period: CGFloat, random: inout SeededRandom) {
        self.period = period
        let count = Int((length / period).rounded(.up)) + 3
        knots = (0..<count).map { _ in random.next() * 2 - 1 }
    }

    /// A value in `-1...1` at distance `s` along the axis.
    func value(at s: CGFloat) -> CGFloat {
        let t = max(0, s) / period
        let index = Int(t)
        let f = t - CGFloat(index)
        let eased = f * f * (3 - 2 * f)
        let a = knots[min(index, knots.count - 1)]
        let b = knots[min(index + 1, knots.count - 1)]
        return a + (b - a) * eased
    }
}

// MARK: - Lines

enum Ink {
    /// How unsteady a pen is: `amplitude` points of sideways drift at a `wavelength`.
    struct Hand {
        let amplitude: CGFloat
        let wavelength: CGFloat

        /// Felt pen: the ink line and the button outline.
        static let felt = Hand(amplitude: 0.8, wavelength: 80)
    }

    /// Total length along a polyline.
    static func length(of points: [CGPoint]) -> CGFloat {
        let count = points.count
        guard count > 1 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<count {
            let dx = points[i].x - points[i - 1].x
            let dy = points[i].y - points[i - 1].y
            total += (dx * dx + dy * dy).squareRoot()
        }
        return total
    }

    /// The polyline resampled every `step` points of arc length, ends included, so a
    /// wobble applied afterwards has an even density of points to move.
    static func resample(_ points: [CGPoint], step: CGFloat) -> [CGPoint] {
        let pointCount = points.count
        guard pointCount > 1 else { return points }
        let total = length(of: points)
        guard total > 0 else { return [points[0]] }
        let count = max(2, Int((total / step).rounded()) + 1)
        var result: [CGPoint] = []
        result.reserveCapacity(count)

        let invCount = total / CGFloat(count - 1)
        var segment = 0
        var segmentStart: CGFloat = 0
        var a = points[0]
        var b = points[1]
        var segDx = b.x - a.x
        var segDy = b.y - a.y
        var segmentLength = (segDx * segDx + segDy * segDy).squareRoot()

        for k in 0..<count {
            let s = CGFloat(k) * invCount
            while segment < pointCount - 2 && segmentStart + segmentLength < s {
                segmentStart += segmentLength
                segment += 1
                a = b
                b = points[segment + 1]
                segDx = b.x - a.x
                segDy = b.y - a.y
                segmentLength = (segDx * segDx + segDy * segDy).squareRoot()
            }
            let t = segmentLength > 0 ? min(1, (s - segmentStart) / segmentLength) : 0
            result.append(CGPoint(x: a.x + segDx * t, y: a.y + segDy * t))
        }
        return result
    }

    /// The polyline as a hand would draw it: resampled, then pushed along its normals by
    /// smooth noise. Short lines wobble less — `clamp(L / 120, 0.2, 1.4)` — or a two-point
    /// tick would wave like a long rule.
    static func wobble(
        _ points: [CGPoint],
        hand: Hand,
        strength: CGFloat = 1,
        step: CGFloat = 1.8,
        random: SeededRandom
    ) -> [CGPoint] {
        let dense = resample(points, step: step)
        let n = dense.count
        guard n > 2, strength > 0 else { return dense }
        var noiseRandom = random.fork("noise")
        let total = length(of: dense)
        let low = Noise1D(length: total, period: hand.wavelength, random: &noiseRandom)
        let mid = Noise1D(length: total, period: hand.wavelength * 0.3, random: &noiseRandom)
        let amplitude = hand.amplitude * strength * min(max(total / 120, 0.2), 1.4)

        var result: [CGPoint] = []
        result.reserveCapacity(n)
        var s: CGFloat = 0
        for i in 0..<n {
            let pt = dense[i]
            if i > 0 {
                let dx = pt.x - dense[i - 1].x
                let dy = pt.y - dense[i - 1].y
                s += (dx * dx + dy * dy).squareRoot()
            }
            let before = dense[i > 0 ? i - 1 : 0]
            let after = dense[i + 1 < n ? i + 1 : n - 1]
            let tx = after.x - before.x
            let ty = after.y - before.y
            let norm = (tx * tx + ty * ty).squareRoot()
            guard norm > 0 else {
                result.append(pt)
                continue
            }
            let scale = amplitude * (low.value(at: s) + 0.3 * mid.value(at: s)) / norm
            result.append(CGPoint(x: pt.x + ty * scale, y: pt.y - tx * scale))
        }
        return result
    }

    /// Cuts a polyline into dashes of `on` points separated by `off`, each its own short
    /// stroke — a pencil lifts between dashes rather than drawing one dashed line.
    static func dashes(along points: [CGPoint], on: CGFloat, off: CGFloat, lead: CGFloat = 0) -> [[CGPoint]] {
        let dense = resample(points, step: 1)
        let n = dense.count
        guard n > 1 else { return [] }
        let period = on + off
        var dashes: [[CGPoint]] = []
        var current: [CGPoint] = []
        current.reserveCapacity(Int(on) + 2)
        var s: CGFloat = 0
        for i in 0..<n {
            let pt = dense[i]
            if i > 0 {
                let dx = pt.x - dense[i - 1].x
                let dy = pt.y - dense[i - 1].y
                s += (dx * dx + dy * dy).squareRoot()
            }
            let phase = s - lead
            let drawing = phase >= 0 && phase.truncatingRemainder(dividingBy: period) < on
            if drawing {
                current.append(pt)
            } else if !current.isEmpty {
                if current.count > 1 { dashes.append(current) }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count > 1 { dashes.append(current) }
        return dashes
    }

    /// A rounded rectangle as a polygon, clockwise from the top-right corner's start.
    static func roundedRect(_ rect: CGRect, radius: CGFloat, steps: Int = 5) -> [CGPoint] {
        let r = min(radius, rect.width / 2, rect.height / 2)
        func arc(_ cx: CGFloat, _ cy: CGFloat, _ start: CGFloat) -> [CGPoint] {
            (0...steps).map { i in
                let a = start + CGFloat(i) / CGFloat(steps) * .pi / 2
                return CGPoint(x: cx + cos(a) * r, y: cy + sin(a) * r)
            }
        }
        return arc(rect.maxX - r, rect.minY + r, -.pi / 2)
            + arc(rect.maxX - r, rect.maxY - r, 0)
            + arc(rect.minX + r, rect.maxY - r, .pi / 2)
            + arc(rect.minX + r, rect.minY + r, .pi)
    }

    /// A box drawn in one pen stroke: it starts partway along the top edge, goes all the
    /// way round and runs a little past where it began, the way an outline is closed by
    /// hand rather than by a machine.
    static func penBox(_ rect: CGRect, radius: CGFloat, random: SeededRandom) -> [CGPoint] {
        var r = random.fork("box")
        let ring = roundedRect(rect, radius: radius)
        // The top edge runs from the last point (top-left arc end) to the first (top-right
        // arc start); begin somewhere along it.
        let start = ring[ring.count - 1], end = ring[0]
        let t = r.range(0.12, 0.22)
        let entry = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y)
        let overlap = CGPoint(x: entry.x + r.range(0.9, 1.4), y: entry.y + r.range(-0.3, 0.3))
        return [entry] + ring + [entry, overlap]
    }
}

// MARK: - Paper

enum Paper {
    /// The outline of a sheet `size` points large, clockwise from the top-left. The top
    /// edge is torn — deep low-frequency bites with fine fibres — when `tornTop` is set;
    /// every other edge is a guillotine cut, all but straight. The tear eats into the
    /// sheet, never out of it, so the outline stays inside its rectangle.
    static func outline(size: CGSize, tornTop: Bool, random: SeededRandom) -> [CGPoint] {
        func side(_ length: CGFloat, torn: Bool, _ name: String) -> [(u: CGFloat, depth: CGFloat)] {
            var r = random.fork(name)
            let low = Noise1D(length: length, period: 22, random: &r)
            let mid = Noise1D(length: length, period: 3.2, random: &r)
            let high = Noise1D(length: length, period: 0.9, random: &r)
            let (base, lowAmp, midAmp, highAmp, step): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = torn
                ? (2.5, 1.5, 1.15, 0.6, 1.7)
                : (0.55, 0.16, 0, 0.05, 14)
            let count = max(2, Int((length / step).rounded()))
            return (0...count).map { i in
                let u = CGFloat(i) / CGFloat(count) * length
                // Fade toward the corners so adjacent edges meet cleanly.
                let fade = min(1, u / 7, (length - u) / 7)
                let depth = max(0.15, base + lowAmp * low.value(at: u) + midAmp * mid.value(at: u)
                    + highAmp * high.value(at: u)) * (0.35 + 0.65 * fade)
                return (u, depth)
            }
        }
        let w = size.width, h = size.height
        return side(w, torn: tornTop, "top").map { CGPoint(x: $0.u, y: $0.depth) }
            + side(h, torn: false, "right").map { CGPoint(x: w - $0.depth, y: $0.u) }
            + side(w, torn: false, "bottom").map { CGPoint(x: w - $0.u, y: h - $0.depth) }
            + side(h, torn: false, "left").map { CGPoint(x: $0.depth, y: h - $0.u) }
    }

    /// A strip of masking tape `size` points large: straight long edges and two torn
    /// short ends that zig-zag in by up to about two points.
    static func tape(size: CGSize, random: SeededRandom) -> [CGPoint] {
        func end(x: CGFloat, inward: CGFloat, _ name: String) -> [CGPoint] {
            var r = random.fork(name)
            let slant = r.range(-1.6, 1.6)
            let pitch = r.range(1.7, 2.3)
            var points: [CGPoint] = []
            var y: CGFloat = 0
            var k = 0
            while y < size.height + 0.1 {
                let clamped = min(y, size.height)
                let depth = k % 2 == 1 ? r.range(0.8, 1.9) : 0.2
                points.append(CGPoint(x: x + inward * (depth + slant * clamped / size.height), y: clamped))
                y += pitch
                k += 1
            }
            return points
        }
        return end(x: 0.5, inward: 1, "left") + end(x: size.width - 0.5, inward: -1, "right").reversed()
    }
}

// MARK: - Sparkline

enum Sparkline {
    /// The vertical range of the charts, in percent from each day's open (its first
    /// close). One scale is shared by every coin, so the line that moves more is the coin
    /// that moved more; a fit-to-data scale would stretch a 0.01% day and a 5% day to the
    /// same height.
    struct Scale: Equatable {
        let low: Double
        let high: Double
    }

    /// The smallest range a chart shows, in percentage points. Quieter days than this
    /// draw as a near-flat line — the honest shape of a quiet day.
    static let minimumSpan: Double = 2

    /// Single-pass min/max percentage move from `closes[0]` without allocating an array.
    private static func moveBounds(of closes: [Double]) -> (low: Double, high: Double)? {
        guard closes.count > 1, let open = closes.first, open.isFinite, open > 0 else { return nil }
        var minClose = open
        var maxClose = open
        for i in 1..<closes.count {
            let v = closes[i]
            if v < minClose { minClose = v }
            if v > maxClose { maxClose = v }
        }
        let invOpen = 100.0 / open
        return ((minClose - open) * invOpen, (maxClose - open) * invOpen)
    }

    /// One scale covering every series, widened around its midpoint to `minimumSpan`.
    /// Nil when no series has a line to draw.
    static func scale(for series: [[Double]], minimumSpan: Double = minimumSpan) -> Scale? {
        var low = Double.infinity
        var high = -Double.infinity
        var found = false
        for closes in series {
            guard let bounds = moveBounds(of: closes) else { continue }
            if bounds.low < low { low = bounds.low }
            if bounds.high > high { high = bounds.high }
            found = true
        }
        guard found else { return nil }
        if high - low < minimumSpan {
            let mid = (low + high) / 2
            low = mid - minimumSpan / 2
            high = mid + minimumSpan / 2
        }
        return Scale(low: low, high: high)
    }

    /// A shared vertical span (in percentage points) across every series, never narrower
    /// than `minimumSpan`. Sharing the *span* rather than absolute bounds keeps 1% equal
    /// in height across coins without crushing a down-day coin to the bottom of its box.
    static func sharedSpan(for series: [[Double]], minimumSpan: Double = minimumSpan) -> Double? {
        var widest = -Double.infinity
        var found = false
        for closes in series {
            guard let bounds = moveBounds(of: closes) else { continue }
            let span = bounds.high - bounds.low
            if span > widest { widest = span }
            found = true
        }
        guard found else { return nil }
        return max(widest, minimumSpan)
    }

    /// Centers `sharedSpan` around this series' own vertical midpoint so the sparkline
    /// sits comfortably inside its plot while preserving honest cross-coin amplitude.
    static func scale(for closes: [Double], sharedSpan: Double) -> Scale? {
        guard sharedSpan > 0, let bounds = moveBounds(of: closes) else { return nil }
        let mid = (bounds.low + bounds.high) / 2
        return Scale(low: mid - sharedSpan / 2, high: mid + sharedSpan / 2)
    }

    /// Each close as a percentage move from the first. Empty when the open is not a
    /// usable price, rather than dividing by it.
    static func percentMoves(_ closes: [Double]) -> [Double] {
        guard let open = closes.first, open.isFinite, open > 0 else { return [] }
        let invOpen = 100.0 / open
        return closes.map { ($0 - open) * invOpen }
    }

    /// The day's closes laid into `rect` on `scale`, oldest on the left, higher at the
    /// top (the caller draws into a flipped view).
    static func points(values: [Double], scale: Scale, in rect: CGRect) -> [CGPoint] {
        let count = values.count
        let span = scale.high - scale.low
        guard count > 1, span > 0, let open = values.first, open.isFinite, open > 0 else { return [] }
        let invOpen = 100.0 / open
        let invSpan = 1.0 / span
        let xStep = rect.width / CGFloat(count - 1)
        let minX = rect.minX
        let maxY = rect.maxY
        let height = rect.height
        let scaleLow = scale.low

        var result: [CGPoint] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let move = (values[index] - open) * invOpen
            let normalized = min(max((move - scaleLow) * invSpan, 0), 1)
            result.append(CGPoint(
                x: minX + CGFloat(index) * xStep,
                y: maxY - CGFloat(normalized) * height
            ))
        }
        return result
    }

    /// A monotone cubic through the samples, `subdivisions` points per span (Fritsch–
    /// Carlson). It passes through every close and never overshoots between two of them,
    /// so the curve cannot invent a high or a low the market did not print.
    static func smooth(_ points: [CGPoint], subdivisions: Int = 3) -> [CGPoint] {
        let n = points.count
        guard n > 2 else { return points }

        var slopes = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = points[i + 1].x - points[i].x
            slopes[i] = dx == 0 ? 0 : (points[i + 1].y - points[i].y) / dx
        }

        var tangents = [CGFloat](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            let s0 = slopes[i - 1], s1 = slopes[i]
            tangents[i] = s0 * s1 <= 0 ? 0 : (s0 + s1) * 0.5
        }
        for i in 0..<(n - 1) {
            let slope = slopes[i]
            guard slope != 0 else {
                tangents[i] = 0
                tangents[i + 1] = 0
                continue
            }
            let a = tangents[i] / slope
            let b = tangents[i + 1] / slope
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                tangents[i] = t * a * slope
                tangents[i + 1] = t * b * slope
            }
        }

        var result: [CGPoint] = []
        result.reserveCapacity((n - 1) * subdivisions + 1)
        let invSub = 1.0 / CGFloat(subdivisions)
        for i in 0..<(n - 1) {
            let p0 = points[i]
            let p1 = points[i + 1]
            let h = p1.x - p0.x
            let y0 = p0.y
            let y1 = p1.y
            let m0 = h * tangents[i]
            let m1 = h * tangents[i + 1]
            for j in 0..<subdivisions {
                let t = CGFloat(j) * invSub
                let t2 = t * t
                let t3 = t2 * t
                let y = (2 * t3 - 3 * t2 + 1) * y0 + (t3 - 2 * t2 + t) * m0
                    + (-2 * t3 + 3 * t2) * y1 + (t3 - t2) * m1
                result.append(CGPoint(x: p0.x + h * t, y: y))
            }
        }
        result.append(points[n - 1])
        return result
    }
}
