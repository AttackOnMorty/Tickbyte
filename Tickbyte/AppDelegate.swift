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
    private var lastPanelFetch: Date?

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
        // A two-state status button retains AppKit's native illuminated pill while the
        // custom panel is open. A momentary button clears its highlight on mouse-up.
        button.setButtonType(.pushOnPushOff)
        button.state = .off
        button.action = #selector(statusBarButtonClicked)
        button.target = self
        // Act on press, the way a menu does. On mouse *up* the app's first click while it
        // is inactive is swallowed by activation, so the panel would need two clicks to
        // open — which is what `NSStatusItem.menu` used to hide from us.
        button.sendAction(on: [.leftMouseDown])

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
        statusBarTimer = Timer.scheduledTimer(withTimeInterval: AppConfiguration.UI.statusBarUpdateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusBarTitle()
                // The open panel ticks with the bar, not per message.
                if self?.webSocketManager.isPanelVisible == true {
                    self?.refreshPanel()
                }
            }
        }
    }

    private func updateStatusBarTitle() {
        guard let button = statusBarItem.button else { return }

        let title = createStatusBarTitle()
        // F9: only touch the UI when something actually changed. Colour is part of the
        // title here, so the comparison covers the ranges too.
        guard title != lastStatusTitle else { return }
        lastStatusTitle = title
        button.attributedTitle = attributedStatusTitle(title)
    }

    /// The glance shows every selected coin, in catalog order.
    private func createStatusBarTitle() -> StatusBarText.Title {
        let items = webSocketManager.selectedSymbols.compactMap { symbol -> StatusBarText.Item? in
            guard let price = webSocketManager.prices[symbol] else { return nil }
            let isStale: Bool
            switch webSocketManager.connectionStates[symbol] {
            case .disconnected, .error: isStale = true
            case .connecting, .connected, .none: isStale = false
            }
            return StatusBarText.Item(
                code: SymbolCatalog.displayCode(for: symbol),
                price: price,
                isStale: isStale
            )
        }
        return StatusBarText.make(items: items)
    }

    /// One size and one opaque ink for code and price (`LooseleafTheme.MenuBar` explains
    /// why the bar gets no secondary grey); a failed item dims as a whole.
    private func attributedStatusTitle(_ title: StatusBarText.Title) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: title.text,
            attributes: [
                .font: LooseleafTheme.mono(size: LooseleafTheme.TypeSize.menuBar),
                .foregroundColor: LooseleafTheme.MenuBar.ink,
            ]
        )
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
        let coins = webSocketManager.availableSymbols.map(coin(for:))
        let series = coins.compactMap { coin -> [Double]? in
            if case .points(let closes) = coin.dayChart { return closes }
            return nil
        }
        return PanelSnapshot(coins: coins, chartScale: Sparkline.scale(for: series))
    }

    private func coin(for symbol: String) -> PanelSnapshot.Coin {
        let dayChart: PanelSnapshot.DayChart
        if let points = webSocketManager.dayChartPoints[symbol] {
            dayChart = .points(points.map(\.close))
        } else if webSocketManager.unavailableDayCharts.contains(symbol) {
            dayChart = .unavailable
        } else {
            dayChart = .loading
        }

        let status = PanelText.status(state: webSocketManager.connectionStates[symbol])
        return PanelSnapshot.Coin(
            symbol: symbol,
            code: SymbolCatalog.displayCode(for: symbol),
            price: webSocketManager.prices[symbol] ?? PriceFormatter.placeholder,
            change: PanelText.change(fromRaw: webSocketManager.priceChanges[symbol] ?? ""),
            dayChart: dayChart,
            status: status,
            tag: PanelText.tag(for: status, lastTrade: webSocketManager.priceTimes[symbol])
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
    func panelViewDidRequestQuit(_ view: TickerPanelView) {
        logger.info("Quit requested")
        statusBarTimer?.invalidate()
        webSocketManager.disconnectWebSockets()
        NSApplication.shared.terminate(nil)
    }
}
