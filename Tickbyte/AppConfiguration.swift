//
//  AppConfiguration.swift
//  Tickbyte
//
//  Created by Luke Mao on 5/2/2025.
//

import Foundation

struct AppConfiguration {
    struct API {
        /// Binance's market-data-only hosts. `api.binance.com` and `stream.binance.com`
        /// refuse US addresses (HTTP 451); these serve the same public endpoints and
        /// streams without the restriction.
        static let binanceBaseURL = "https://data-api.binance.vision/api/v3"
        static let binanceWebSocketURL = "wss://data-stream.binance.vision/ws"
    }

    struct UI {
        /// Plain text shown before the first price arrives.
        static let loadingText = "Loading…"
        static let statusBarUpdateInterval: TimeInterval = 1.0
        /// Skip the price refetch if the panel reopened within this window.
        static let panelFetchDebounce: TimeInterval = 10
    }

    struct WebSocket {
        static let reconnectDelay: TimeInterval = 5.0
        static let maxReconnectDelay: TimeInterval = 60.0
        /// Send a keepalive ping this often to detect a half-open connection.
        static let pingInterval: TimeInterval = 30.0
    }

    struct UserDefaultsKeys {
        static let selectedCryptos = "selectedCryptos"
        static let changeColorScheme = "changeColorScheme"
    }

    struct Logging {
        static let subsystem = "attackonmorty.tickbyte"
    }

    struct Defaults {
        static let selectedCryptos = ["btcusdt", "ethusdt"]
    }
}
