//
//  PriceFormatter.swift
//  Tickbyte
//

import Foundation

/// Single source of truth for turning raw feed strings into display text.
///
/// Formats typical finite prices and percentages directly into UTF-8 ASCII buffers to avoid
/// ICU `NumberFormatter` and `String(format:)` overhead on the live tick hot path, falling
/// back to a reused `NumberFormatter` only for extreme magnitudes beyond `Int64` range.
/// Unparseable input returns `placeholder` rather than echoing raw feed strings.
enum PriceFormatter {
    static let placeholder = "—"

    private static let fallbackWholeFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    /// Formats a price with magnitude-dependent precision (keyed on |value|):
    /// >= 1000 → whole dollars, >= 1 → 2 decimals, < 1 → 4 decimals.
    static func price(_ raw: String) -> String {
        guard let value = Double(raw), value.isFinite else { return placeholder }
        return price(from: value)
    }

    /// Formats an already-parsed finite price without re-parsing its string form.
    static func price(from value: Double) -> String {
        guard value.isFinite else { return placeholder }
        let magnitude = abs(value)
        if magnitude >= 1000 {
            if magnitude >= 1e15 {
                return fallbackWholeFormatter.string(from: NSNumber(value: value)) ?? placeholder
            }
            return formatFixed(value, fractionDigits: 0, grouping: true, signed: false)
        } else if magnitude >= 1 {
            return formatFixed(value, fractionDigits: 2, grouping: true, signed: false)
        } else {
            return formatFixed(value, fractionDigits: 4, grouping: true, signed: false)
        }
    }

    /// Formats a change percentage as a signed, 2-decimal value with a trailing `%`.
    static func percent(_ raw: String) -> String {
        guard let value = Double(raw), value.isFinite else { return placeholder }
        return percent(from: value)
    }

    /// Formats an already-parsed finite percentage without re-parsing its string form.
    static func percent(from value: Double) -> String {
        guard value.isFinite else { return placeholder }
        if abs(value) >= 1e13 {
            return String(format: "%+.2f%%", value)
        }
        return formatFixed(value, fractionDigits: 2, grouping: false, signed: true, suffix: 0x25 /* '%' */)
    }

    /// The numeric value of a raw percentage string, for choosing a colour. Parses the
    /// raw number directly — never a previously formatted string — so there is no
    /// format/parse round-trip.
    static func percentValue(_ raw: String) -> Double? {
        guard let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    /// Computes a raw percentage change string from a live price and the UTC-day open.
    /// Returns `nil` when either input is unparseable or the open is not positive.
    static func changePercent(current rawCurrent: String, open rawOpen: String) -> String? {
        guard let current = Double(rawCurrent), current.isFinite,
              let open = Double(rawOpen), open.isFinite, open > 0 else {
            return nil
        }
        return String((current - open) / open * 100)
    }

    /// Computes a finite percentage change from already-parsed live and open prices.
    static func changePercentValue(current: Double, open: Double) -> Double? {
        guard current.isFinite, open.isFinite, open > 0 else { return nil }
        let delta = (current - open) / open * 100
        return delta.isFinite ? delta : nil
    }

    /// Zero-ICU fixed-point ASCII formatter using banker's rounding (half-to-even),
    /// matching `NumberFormatter` and `printf("%+.2f")` semantics.
    private static func formatFixed(
        _ value: Double,
        fractionDigits: Int,
        grouping: Bool,
        signed: Bool,
        suffix: UInt8? = nil
    ) -> String {
        let scale: Double
        let divisor: UInt64
        switch fractionDigits {
        case 0: scale = 1; divisor = 1
        case 2: scale = 100; divisor = 100
        case 4: scale = 10_000; divisor = 10_000
        default: scale = 1; divisor = 1
        }

        let isNegative = value.sign == .minus
        let scaled = (abs(value) * scale).rounded(.toNearestOrEven)
        let totalUnits = UInt64(scaled)
        let intPart = totalUnits / divisor
        let fracPart = totalUnits % divisor

        // Build right-to-left in a stack buffer (zero heap allocations).
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { buffer in
            var pos = 32

            if let suffix {
                pos -= 1
                buffer[pos] = suffix
            }

            if fractionDigits > 0 {
                var f = fracPart
                for _ in 0..<fractionDigits {
                    pos -= 1
                    buffer[pos] = UInt8(48 &+ (f % 10))
                    f /= 10
                }
                pos -= 1
                buffer[pos] = 0x2E // '.'
            }

            var n = intPart
            var digitsWritten = 0
            repeat {
                if grouping && digitsWritten > 0 && digitsWritten % 3 == 0 {
                    pos -= 1
                    buffer[pos] = 0x2C // ','
                }
                pos -= 1
                buffer[pos] = UInt8(48 &+ (n % 10))
                n /= 10
                digitsWritten += 1
            } while n > 0

            if isNegative && (totalUnits > 0 || (signed && value < 0)) {
                pos -= 1
                buffer[pos] = 0x2D // '-'
            } else if signed {
                pos -= 1
                buffer[pos] = 0x2B // '+'
            }

            return String(decoding: buffer[pos..<32], as: UTF8.self)
        }
    }
}
