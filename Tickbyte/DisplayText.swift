//
//  DisplayText.swift
//  Tickbyte
//
//  Pure builders for the menu-bar title and the panel's strings. Foundation-only so they
//  are testable without AppKit.
//

import Foundation

/// Text for the panel. The panel owns colour and layout; this owns the words, so the
/// wording rules (state tags, signed percentages, placeholders) can be tested without a
/// live socket.
enum PanelText {
    /// One socket's health, as the panel shows it beside that coin.
    enum Status: Equatable {
        case live
        case connecting
        case lost
    }

    /// Not-yet-connected counts as connecting, not lost: a socket that has never failed
    /// is still on its way — the same rule the menu bar uses for dimming.
    static func status(state: ConnectionState?) -> Status {
        switch state {
        case .connected: return .live
        case .connecting, .none: return .connecting
        case .disconnected, .error: return .lost
        }
    }

    /// The tag beside a coin's code. A healthy feed is self-evident from the ticking
    /// price, so `live` has none; only states that need attention are labelled. A lost
    /// feed says when its last trade arrived, so the frozen price can be judged.
    static func tag(for status: Status, lastTrade: Date?, timeZone: TimeZone = .current) -> String? {
        switch status {
        case .live: return nil
        case .connecting: return "CONNECTING"
        case .lost:
            guard let lastTrade else { return "LOST" }
            return "LOST · \(clockTime(lastTrade, timeZone: timeZone))"
        }
    }

    /// Stamped across a lost coin's chart.
    static let lostStamp = "NO FEED"

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static func clockTime(_ date: Date, timeZone: TimeZone) -> String {
        clockFormatter.timeZone = timeZone
        return clockFormatter.string(from: date)
    }

    enum Direction {
        case up, down, flat
    }

    /// Colour roles, kept as names so the AppKit layer maps them to tokens without the
    /// colour decision living in a view.
    enum ColorRole {
        case red, green, pencil
    }

    struct Change {
        let text: String
        let direction: Direction
    }

    /// The sign and the colour carry the direction — no arrow, which would be a third
    /// encoding of the same fact. Zero is flat, not up: a print of `+0.00%` is not a move.
    static func change(fromRaw raw: String) -> Change {
        guard let value = PriceFormatter.percentValue(raw) else {
            return Change(text: PriceFormatter.placeholder, direction: .flat)
        }
        let direction: Direction = value > 0 ? .up : value < 0 ? .down : .flat
        return Change(text: PriceFormatter.percent(raw), direction: direction)
    }

    /// Tape: red marks an advance, green a decline. Zero stays pencil — it is not a
    /// move (ADR 0003).
    static func changeColorRole(_ direction: Direction) -> ColorRole {
        switch direction {
        case .up: return .red
        case .down: return .green
        case .flat: return .pencil
        }
    }

    /// Copy and marks for the UTC-day sparkline. Zero closes after a successful
    /// fetch is a new session, not a load; one close is a print without a path.
    enum Chart {
        static let loading = "LOADING"
        static let unavailable = "NO DATA"
        static let open = "OPEN"

        enum Marks: Equatable {
            case none
            case dot
            case line([Double])
        }

        static func marks(points: [Double]) -> Marks {
            switch points.count {
            case 0: return .none
            case 1: return .dot
            default: return .line(points)
            }
        }
    }
}

/// Builds the status-bar title from already-resolved per-symbol items, together with the
/// exact ranges to colour. Ranges are computed by construction rather than by searching
/// the finished string, so a placeholder value can never make a colour land on the wrong
/// token.
///
/// Staleness is shown by dimming the whole item rather than by adding a warning glyph —
/// the menu bar has no room for ornament, and opacity already encodes state everywhere
/// else in the system.
enum StatusBarText {
    struct Item {
        let code: String
        let price: String
        /// A price is stale only after a confirmed socket failure. Connecting and
        /// not-yet-connected items remain readable while loading.
        let isStale: Bool
    }

    /// `Equatable` so the caller can skip touching the status bar when nothing changed —
    /// colour shifts count as changes, which a plain string comparison would miss.
    struct Title: Equatable {
        let text: String
        /// Ticker codes of live items. The bar currently draws these in the same ink as
        /// the prices (`LooseleafTheme.MenuBar`); the split is kept so the title stays a
        /// structured description rather than a string to be re-parsed.
        let codeRanges: [NSRange]
        /// Prices of live items.
        let valueRanges: [NSRange]
        /// Whole items whose sockets have genuinely failed — dimmed, never hidden.
        let staleRanges: [NSRange]
    }

    /// Wide enough that the eye groups each code with its own price. Spacing, not a
    /// divider, separates the pair.
    private static let separator = "  "

    static func make(items: [Item]) -> Title {
        guard !items.isEmpty else {
            let text = AppConfiguration.UI.loadingText
            return Title(
                text: text,
                codeRanges: [],
                valueRanges: [],
                staleRanges: []
            )
        }

        var text = ""
        var codeRanges: [NSRange] = []
        var valueRanges: [NSRange] = []
        var staleRanges: [NSRange] = []

        for item in items {
            if !text.isEmpty { text += separator }
            let start = (text as NSString).length
            let codeLength = (item.code as NSString).length
            text += "\(item.code) \(item.price)"
            let itemLength = (text as NSString).length - start

            if !item.isStale {
                codeRanges.append(NSRange(location: start, length: codeLength))
                valueRanges.append(NSRange(location: start + codeLength + 1, length: itemLength - codeLength - 1))
            } else {
                staleRanges.append(NSRange(location: start, length: itemLength))
            }
        }

        return Title(text: text, codeRanges: codeRanges, valueRanges: valueRanges, staleRanges: staleRanges)
    }
}
