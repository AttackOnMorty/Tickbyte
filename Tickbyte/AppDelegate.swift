//
//  AppDelegate.swift
//  Tickbyte
//
//  Created by Luke Mao on 5/2/2025.
//

import Cocoa
import SwiftUI
import os.log

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarItem: NSStatusItem!
    private let webSocketManager = WebSocketManager()
    private let logger = Logger(subsystem: AppConfiguration.Logging.subsystem, category: "AppDelegate")

    private lazy var panelController = TickerPanelController(symbols: webSocketManager.availableSymbols)
    private var statusBarTimer: Timer?
    private var lastStatusTitle: StatusBarText.Title?
    private lazy var statusBarBaseAttributes: [NSAttributedString.Key: Any] = [
        .font: LooseleafTheme.mono(size: LooseleafTheme.TypeSize.menuBar),
        .foregroundColor: LooseleafTheme.MenuBar.ink,
    ]
    private var lastPanelFetch: Date?
    private var menuBarDisplay: MenuBarDisplay = .from(
        rawSymbols: UserDefaults.standard.stringArray(forKey: AppConfiguration.UserDefaultsKeys.selectedCryptos)
    )
    private var changeColorScheme: PanelText.ChangeColorScheme = .from(
        rawValue: UserDefaults.standard.string(forKey: AppConfiguration.UserDefaultsKeys.changeColorScheme)
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("Application launching...")
        setupMainMenu()
        setupStatusBarItem()
        setupPanel()
        setupObservers()
        startPriceUpdates()
        logger.info("Application launched successfully")
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Application terminating...")
        statusBarTimer?.invalidate()
        webSocketManager.disconnectWebSockets()
    }

    /// Menu-bar-only apps still need a main menu for standard keyboard command routing.
    /// The menu is not shown in the custom panel, but gives AppKit a native ⌘Q command.
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let applicationItem = NSMenuItem()
        mainMenu.addItem(applicationItem)

        let applicationMenu = NSMenu()
        let quitItem = NSMenuItem(
            title: "Quit Tickbyte",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = .command
        applicationMenu.addItem(quitItem)
        applicationItem.submenu = applicationMenu

        NSApplication.shared.mainMenu = mainMenu
    }

    private func setupStatusBarItem() {
        statusBarItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        guard let button = statusBarItem.button else {
            logger.error("Failed to create status bar button")
            return
        }

        button.attributedTitle = attributedStatusTitle(StatusBarText.make(items: []))
        button.toolTip = "Tickbyte"
        button.setAccessibilityLabel("Tickbyte")
        // A two-state status button retains AppKit's native illuminated pill while the
        // custom panel is open. A momentary button clears its highlight on mouse-up.
        button.setButtonType(.pushOnPushOff)
        button.state = .off
        button.action = #selector(statusBarButtonClicked)
        button.target = self
        // Act on press, the way a menu does. On mouse *up* the app's first click while it
        // is inactive is swallowed by activation, so the panel would need two clicks to
        // open — which is what `NSStatusItem.menu` used to hide from us.
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])

        logger.info("Status bar item created")
    }

    private func setupPanel() {
        panelController.contentView.delegate = self
        panelController.onOpen = { [weak self] in self?.panelWillOpen() }
        panelController.onClose = { [weak self] in self?.webSocketManager.isPanelVisible = false }
    }

    private func setupObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dataDidChange(_:)),
            name: .connectionStateChanged,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func systemDidWake(_ notification: Notification) {
        webSocketManager.reconnectAll()
    }

    // MARK: - Status bar

    private func startPriceUpdates() {
        let timer = Timer.scheduledTimer(withTimeInterval: AppConfiguration.UI.statusBarUpdateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateStatusBarTitle()
                // The open panel ticks with the bar, not per message.
                if self.webSocketManager.isPanelVisible {
                    self.refreshPanel()
                }
            }
        }
        // Allow macOS timer coalescing so the 1 Hz menu bar tick shares CPU wakeups.
        timer.tolerance = 0.2
        statusBarTimer = timer
    }

    private func updateStatusBarTitle() {
        guard let button = statusBarItem.button else { return }

        let title = createStatusBarTitle()
        // F9: only touch the UI when something actually changed. Colour is part of the
        // title here, so the comparison covers the ranges too.
        guard title != lastStatusTitle else { return }
        lastStatusTitle = title
        button.attributedTitle = attributedStatusTitle(title)
        let statusSuffix = title.staleRanges.isEmpty ? "" : " (offline)"
        button.toolTip = "Tickbyte — \(title.text)\(statusSuffix)"
        button.setAccessibilityLabel("Tickbyte, \(title.text)\(statusSuffix)")
    }

    /// The glance shows whichever coin(s) the user pinned to the menu bar, in catalog order.
    private func createStatusBarTitle() -> StatusBarText.Title {
        let items = menuBarDisplay.symbols.compactMap { symbol -> StatusBarText.Item? in
            let isStale: Bool
            switch webSocketManager.connectionStates[symbol] {
            case .disconnected, .error: isStale = true
            case .connecting: isStale = webSocketManager.failedSinceLastConnect.contains(symbol)
            case .connected, .none: isStale = false
            }
            if let price = webSocketManager.prices[symbol] {
                return StatusBarText.Item(
                    code: SymbolCatalog.displayCode(for: symbol),
                    price: price,
                    isStale: isStale
                )
            }
            // Offline cold start: show dimmed placeholders rather than staying on "Loading…" forever.
            if isStale {
                return StatusBarText.Item(
                    code: SymbolCatalog.displayCode(for: symbol),
                    price: PriceFormatter.placeholder,
                    isStale: true
                )
            }
            return nil
        }
        return StatusBarText.make(items: items)
    }

    /// One size and one opaque ink for code and price (`LooseleafTheme.MenuBar` explains
    /// why the bar gets no secondary grey); a failed item dims as a whole.
    private func attributedStatusTitle(_ title: StatusBarText.Title) -> NSAttributedString {
        guard !title.staleRanges.isEmpty else {
            return NSAttributedString(string: title.text, attributes: statusBarBaseAttributes)
        }
        let result = NSMutableAttributedString(string: title.text, attributes: statusBarBaseAttributes)
        for range in title.staleRanges {
            result.addAttribute(
                .foregroundColor,
                value: LooseleafTheme.MenuBar.stale,
                range: range
            )
        }
        return result
    }

    // MARK: - Panel

    private func panelWillOpen() {
        webSocketManager.isPanelVisible = true
        webSocketManager.retryFailedWebSockets()
        refreshPanel()

        let now = Date()
        if let last = lastPanelFetch, now.timeIntervalSince(last) < AppConfiguration.UI.panelFetchDebounce { return }
        lastPanelFetch = now
        Task { @MainActor in
            await webSocketManager.fetchAllPrices()
            refreshPanel()
        }
    }

    private func refreshPanel() {
        panelController.contentView.update(with: makeSnapshot())
    }

    private func makeSnapshot() -> PanelSnapshot {
        let symbols = webSocketManager.availableSymbols
        var chartsBySymbol: [String: PanelSnapshot.DayChart] = Dictionary(minimumCapacity: symbols.count)
        var allSeries: [[Double]] = []
        allSeries.reserveCapacity(symbols.count)

        for symbol in symbols {
            if let closes = webSocketManager.dayChartCloses[symbol] {
                let series = DayChartData.series(
                    closes: closes,
                    openValue: webSocketManager.openPriceValues[symbol],
                    livePrice: webSocketManager.rawPrices[symbol]
                )
                chartsBySymbol[symbol] = .points(series)
                allSeries.append(series)
            } else if webSocketManager.unavailableDayCharts.contains(symbol) {
                chartsBySymbol[symbol] = .unavailable
            } else {
                chartsBySymbol[symbol] = .loading
            }
        }
        let sharedSpan = Sparkline.sharedSpan(for: allSeries)

        let coins = symbols.map { symbol -> PanelSnapshot.Coin in
            let dayChart = chartsBySymbol[symbol] ?? .loading
            let coinScale: Sparkline.Scale?
            if case .points(let closes) = dayChart, let sharedSpan {
                coinScale = Sparkline.scale(for: closes, sharedSpan: sharedSpan)
            } else {
                coinScale = nil
            }
            let status = PanelText.status(
                state: webSocketManager.connectionStates[symbol],
                hasFailedBefore: webSocketManager.failedSinceLastConnect.contains(symbol)
            )
            let changeValue: Double?
            if let cached = webSocketManager.priceChangeValues[symbol] {
                changeValue = cached
            } else if let raw = webSocketManager.priceChanges[symbol] {
                changeValue = PriceFormatter.percentValue(raw)
            } else {
                changeValue = nil
            }
            return PanelSnapshot.Coin(
                symbol: symbol,
                code: SymbolCatalog.displayCode(for: symbol),
                quote: SymbolCatalog.quoteCode(for: symbol),
                price: webSocketManager.prices[symbol] ?? PriceFormatter.placeholder,
                priceValue: webSocketManager.rawPrices[symbol],
                change: PanelText.change(from: changeValue),
                changeValue: changeValue,
                dayChart: dayChart,
                chartScale: coinScale,
                status: status,
                tag: PanelText.tag(for: status, lastTrade: webSocketManager.priceTimes[symbol])
            )
        }
        return PanelSnapshot(
            coins: coins,
            menuBarDisplay: menuBarDisplay,
            colorScheme: changeColorScheme
        )
    }

    // MARK: - Events

    @objc private func statusBarButtonClicked() {
        guard let button = statusBarItem.button else { return }
        panelController.toggle(relativeTo: button)
    }

    /// A feed connected, dropped or reconnected. Shown at once rather than on the next tick;
    /// only the open panel needs it — when closed the 1 Hz timer covers the visible UI (F6).
    @objc private func dataDidChange(_ notification: Notification) {
        guard webSocketManager.isPanelVisible else { return }
        refreshPanel()
    }
}

extension AppDelegate: TickerPanelViewDelegate {
    func panelView(_ view: TickerPanelView, didSelectMenuBarDisplay display: MenuBarDisplay) {
        guard display != menuBarDisplay else { return }
        menuBarDisplay = display
        UserDefaults.standard.set(display.symbols, forKey: AppConfiguration.UserDefaultsKeys.selectedCryptos)
        updateStatusBarTitle()
        refreshPanel()
    }

    func panelViewDidToggleColorScheme(_ view: TickerPanelView) {
        changeColorScheme = changeColorScheme.toggled
        UserDefaults.standard.set(changeColorScheme.rawValue, forKey: AppConfiguration.UserDefaultsKeys.changeColorScheme)
        refreshPanel()
    }

    func panelViewDidRequestQuit(_ view: TickerPanelView) {
        logger.info("Quit requested")
        statusBarTimer?.invalidate()
        webSocketManager.disconnectWebSockets()
        NSApplication.shared.terminate(nil)
    }
}
