//
//  Symbol.swift
//  Tickbyte
//

import Foundation

/// The fixed set of coins the app supports, and the helpers for validating and
/// displaying them. Membership in `supported` is the security guard: symbols are
/// interpolated unescaped into the WebSocket URL path, so a tampered plist must not
/// be able to inject an arbitrary segment.
enum SymbolCatalog {
    static let supported = ["btcusdt", "ethusdt"]

    /// Keeps only supported symbols, preserving order and dropping duplicates.
    /// Duplicates matter: two menu rows would share one `currencyMenuItems` entry,
    /// leaving one row permanently stale.
    static func validSymbols(from raw: [String]) -> [String] {
        var seen = Set<String>()
        return raw.filter { supported.contains($0) && seen.insert($0).inserted }
    }

    /// "btcusdt" -> "BTC". Strips the trailing "usdt" quote and uppercases the base.
    static func displayCode(for symbol: String) -> String {
        let base = symbol.hasSuffix("usdt") ? String(symbol.dropLast(4)) : symbol
        return base.uppercased()
    }

    /// "btcusdt" -> "USDT". Returns the quote currency code when recognized.
    static func quoteCode(for symbol: String) -> String? {
        symbol.hasSuffix("usdt") ? "USDT" : nil
    }
}

/// Which coins appear in the menu bar ("Glance"). Both coins always remain visible and
/// live inside the dropdown panel; this only controls what occupies menu-bar width.
enum MenuBarDisplay: String, CaseIterable, Equatable {
    case all
    case btc
    case eth

    var title: String {
        switch self {
        case .all: return "ALL"
        case .btc: return "BTC"
        case .eth: return "ETH"
        }
    }

    var symbols: [String] {
        switch self {
        case .all: return SymbolCatalog.supported
        case .btc: return ["btcusdt"]
        case .eth: return ["ethusdt"]
        }
    }

    /// Resolves a persisted symbol list (sanitized through `SymbolCatalog.validSymbols`)
    /// into a display mode. Invalid, tampered, or empty values safely fall back to `.all`.
    static func from(rawSymbols: [String]?) -> MenuBarDisplay {
        guard let rawSymbols else { return .all }
        let valid = SymbolCatalog.validSymbols(from: rawSymbols)
        switch valid {
        case ["btcusdt"]: return .btc
        case ["ethusdt"]: return .eth
        default: return .all
        }
    }
}
