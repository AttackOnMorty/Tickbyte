//
//  TickerPanel.swift
//  Tickbyte
//
//  The dropdown. A borderless panel rather than an `NSMenu` or an `NSPopover`: both of
//  those impose a system material, a shadow and a fixed row shape, and the design is a
//  sheet of paper — torn, taped, casting its own warm shadow.
//
//  Like the menu it replaces, the panel renders state handed to it and owns none — every
//  view is built once and refreshed in place.
//

import AppKit

private typealias Palette = LooseleafTheme.Palette
private typealias Metric = LooseleafTheme.Metric
private typealias TypeSize = LooseleafTheme.TypeSize

/// Everything the panel needs to draw itself, already resolved by the caller.
struct PanelSnapshot: Equatable {
    enum DayChart: Equatable {
        case loading
        case unavailable
        case points([Double])
    }

    struct Coin: Equatable {
        let symbol: String
        /// "BTC" — the same code the menu bar shows, so the two read as one thing.
        let code: String
        /// "USDT" — the quote currency for the pair.
        let quote: String?
        let price: String
        let priceValue: Double?
        let change: PanelText.Change
        let changeValue: Double?
        let dayChart: DayChart
        /// Centered vertical scale computed from the board's shared percentage span.
        let chartScale: Sparkline.Scale?
        let status: PanelText.Status
        /// Nil while live.
        let tag: String?
    }

    let coins: [Coin]
    /// Which coin(s) are pinned to the menu bar.
    let menuBarDisplay: MenuBarDisplay
    /// Active advance/decline colour convention.
    let colorScheme: PanelText.ChangeColorScheme
}

@MainActor
protocol TickerPanelViewDelegate: AnyObject {
    func panelView(_ view: TickerPanelView, didSelectMenuBarDisplay display: MenuBarDisplay)
    func panelViewDidToggleColorScheme(_ view: TickerPanelView)
    func panelViewDidRequestQuit(_ view: TickerPanelView)
}

// MARK: - Coin

/// One coin, all at the same weight: the code (with a state tag only when the feed needs
/// attention), the price and its change on one baseline, then the day in ink. A feed that
/// is not live turns its figures to pencil — the last known value, visibly not ticking.
final class CoinView: NSView {
    private let codeLabel = InkLabel(
        font: LooseleafTheme.hand(size: TypeSize.value, weight: .bold),
        color: Palette.ink
    )
    private let quoteLabel = InkLabel(
        font: LooseleafTheme.hand(size: TypeSize.label),
        color: Palette.pencilText,
        tracking: LooseleafTheme.labelTracking
    )
    private let tagView = StateTagView()
    private let priceLabel = RollingNumberView(
        font: LooseleafTheme.hand(size: TypeSize.hero, weight: .bold),
        color: Palette.ink
    )
    private let changeLabel = RollingNumberView(
        font: LooseleafTheme.hand(size: TypeSize.value, weight: .bold),
        color: Palette.pencil,
        alignment: .right
    )
    private let sparkline: SparklineView
    private var lastCoin: PanelSnapshot.Coin?
    private var lastColorScheme: PanelText.ChangeColorScheme?

    init(symbol: String) {
        sparkline = SparklineView(seed: symbol)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        changeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        priceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sparkline.toolTip = PanelText.chartTooltip
        let head = NSView()
        head.translatesAutoresizingMaskIntoConstraints = false
        head.addSubview(codeLabel)
        head.addSubview(quoteLabel)
        head.addSubview(tagView)
        for view in [head, priceLabel, changeLabel, sparkline] {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            head.leadingAnchor.constraint(equalTo: leadingAnchor),
            head.trailingAnchor.constraint(equalTo: trailingAnchor),
            head.topAnchor.constraint(equalTo: topAnchor),
            head.heightAnchor.constraint(equalToConstant: Metric.headHeight),
            codeLabel.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            codeLabel.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            quoteLabel.leadingAnchor.constraint(equalTo: codeLabel.trailingAnchor, constant: Metric.quoteGap),
            quoteLabel.firstBaselineAnchor.constraint(equalTo: codeLabel.firstBaselineAnchor),
            tagView.trailingAnchor.constraint(equalTo: head.trailingAnchor),
            tagView.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            tagView.leadingAnchor.constraint(greaterThanOrEqualTo: quoteLabel.trailingAnchor, constant: 8),

            priceLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            priceLabel.topAnchor.constraint(equalTo: head.bottomAnchor, constant: Metric.figuresGap),
            changeLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            changeLabel.firstBaselineAnchor.constraint(equalTo: priceLabel.firstBaselineAnchor),
            changeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: priceLabel.trailingAnchor, constant: 8),

            sparkline.leadingAnchor.constraint(equalTo: leadingAnchor),
            sparkline.trailingAnchor.constraint(equalTo: trailingAnchor),
            sparkline.topAnchor.constraint(equalTo: priceLabel.bottomAnchor, constant: Metric.chartGap),
            sparkline.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(with coin: PanelSnapshot.Coin, colorScheme: PanelText.ChangeColorScheme) {
        guard coin != lastCoin || colorScheme != lastColorScheme else { return }
        let prevCoin = lastCoin
        lastCoin = coin
        lastColorScheme = colorScheme

        let live = coin.status == .live
        let changeRole = PanelText.changeColorRole(coin.change.direction, scheme: colorScheme)
        if prevCoin?.code != coin.code {
            codeLabel.text = coin.code
        }
        if prevCoin?.quote != coin.quote {
            if let quote = coin.quote {
                quoteLabel.isHidden = false
                quoteLabel.text = "/\u{2009}\(quote)"
            } else {
                quoteLabel.isHidden = true
                quoteLabel.text = ""
            }
        }
        tagView.update(status: coin.status, text: coin.tag)
        let animateRoll = window?.isVisible == true
        priceLabel.textColor = live ? Palette.ink : Palette.pencil
        priceLabel.setText(coin.price, numericValue: coin.priceValue, animated: animateRoll)
        changeLabel.textColor = live ? changeRole.color : Palette.pencil
        changeLabel.setText(coin.change.text, numericValue: coin.changeValue, animated: animateRoll)
        sparkline.content = SparklineView.Content(
            chart: coin.dayChart,
            endColor: changeRole,
            status: coin.status,
            scale: coin.chartScale
        )
        if prevCoin?.code != coin.code || prevCoin?.quote != coin.quote
            || prevCoin?.price != coin.price || prevCoin?.change.text != coin.change.text
            || prevCoin?.tag != coin.tag {
            setAccessibilityLabel(PanelText.accessibilityLabel(
                code: coin.code,
                quote: coin.quote,
                price: coin.price,
                changeText: coin.change.text,
                tag: coin.tag
            ))
        }
    }
}

// MARK: - Panel content

final class TickerPanelView: NSView {
    weak var delegate: TickerPanelViewDelegate?

    private let sheet = PaperSheetView(seed: "tickbyte")
    private var coinViews: [String: CoinView] = [:]
    private let menuBarOptions = MenuBarDisplay.allCases
    private lazy var menuBarToggle = InkToggleGroup(
        options: menuBarOptions.map { InkToggleGroup.Option(title: $0.title) },
        selectedIndex: menuBarOptions.firstIndex(of: .all) ?? 0,
        seed: "menubar-toggle"
    )
    private let colorSchemeButton = InkColorSchemeButton(scheme: .greenUp, seed: "color-scheme")
    private let quitButton = InkButton(title: "QUIT", seed: "quit", style: .quiet)

    /// - Parameter symbols: every supported coin, in a fixed order. One block per coin is
    ///   built once — the panel is never rebuilt.
    init(symbols: [String]) {
        super.init(frame: .zero)
        buildLayout(symbols: symbols)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { false }

    // MARK: Layout

    private func buildLayout(symbols: [String]) {
        let insets = Metric.shadowInsets
        addSubview(sheet)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Metric.paperWidth + insets.left + insets.right),
            sheet.leadingAnchor.constraint(equalTo: leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: trailingAnchor),
            sheet.topAnchor.constraint(equalTo: topAnchor),
            sheet.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left + Metric.paddingSide),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(insets.right + Metric.paddingSide)),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: insets.top + Metric.paddingTop),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -(insets.bottom + Metric.paddingBottom)),
        ])

        for symbol in symbols {
            let view = CoinView(symbol: symbol)
            coinViews[symbol] = view
            addFullWidth(view, to: stack)
            stack.setCustomSpacing(Metric.coinGap, after: view)
        }
        if let last = symbols.last.flatMap({ coinViews[$0] }) {
            stack.setCustomSpacing(Metric.separatorGapTop, after: last)
        }

        let separator = InkSeparator(seed: "footer-rule")
        addFullWidth(separator, to: stack)
        stack.setCustomSpacing(Metric.separatorGapBottom, after: separator)

        menuBarToggle.toolTip = PanelText.menuBarTooltip
        menuBarToggle.onSelect = { [weak self] index in
            guard let self, index >= 0, index < self.menuBarOptions.count else { return }
            self.delegate?.panelView(self, didSelectMenuBarDisplay: self.menuBarOptions[index])
        }

        colorSchemeButton.target = self
        colorSchemeButton.action = #selector(colorSchemeClicked)

        quitButton.target = self
        quitButton.action = #selector(quitClicked)

        menuBarToggle.nextKeyView = colorSchemeButton
        colorSchemeButton.nextKeyView = quitButton
        quitButton.nextKeyView = menuBarToggle

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(menuBarToggle)
        footer.addSubview(colorSchemeButton)
        footer.addSubview(quitButton)
        NSLayoutConstraint.activate([
            menuBarToggle.leadingAnchor.constraint(
                equalTo: footer.leadingAnchor,
                constant: -InkToggleGroup.overhang
            ),
            menuBarToggle.centerYAnchor.constraint(equalTo: quitButton.centerYAnchor),

            colorSchemeButton.leadingAnchor.constraint(
                equalTo: menuBarToggle.trailingAnchor,
                constant: 8 - InkToggleGroup.overhang - InkColorSchemeButton.overhang
            ),
            colorSchemeButton.centerYAnchor.constraint(equalTo: quitButton.centerYAnchor),
            colorSchemeButton.trailingAnchor.constraint(
                lessThanOrEqualTo: quitButton.leadingAnchor,
                constant: -10 + InkColorSchemeButton.overhang + InkButton.overhang
            ),

            // The button's box sits `overhang` inside its bounds; align the box, not the view.
            quitButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: InkButton.overhang),
            quitButton.topAnchor.constraint(equalTo: footer.topAnchor, constant: -InkButton.overhang),
            quitButton.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: InkButton.overhang),
        ])
        addFullWidth(footer, to: stack)
    }

    private func addFullWidth(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: Refresh

    func update(with snapshot: PanelSnapshot) {
        for coin in snapshot.coins {
            coinViews[coin.symbol]?.update(with: coin, colorScheme: snapshot.colorScheme)
        }
        if let index = menuBarOptions.firstIndex(of: snapshot.menuBarDisplay) {
            menuBarToggle.selectedIndex = index
        }
        colorSchemeButton.scheme = snapshot.colorScheme
    }

    func resetInteractionState() {
        menuBarToggle.resetInteractionState()
        colorSchemeButton.resetInteractionState()
        quitButton.resetInteractionState()
    }

    // MARK: Actions

    @objc private func colorSchemeClicked() {
        delegate?.panelViewDidToggleColorScheme(self)
    }

    @objc private func quitClicked() {
        delegate?.panelViewDidRequestQuit(self)
    }
}

// MARK: - Panel window

/// A borderless window anchored under the status item. It casts no system shadow — the
/// sheet draws its own warm one — and pins the light appearance, because paper does not
/// invert. `NSPanel` (rather than
/// `NSWindow`) so it can take key input for Escape without activating the app.
final class TickerPanel: NSPanel {
    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentView.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.contentView = contentView
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        appearance = NSAppearance(named: .aqua)
        isMovableByWindowBackground = false
        // Clicking the menu bar deactivates the app, so `hidesOnDeactivate` would close
        // the panel a moment before the status item's action reopened it — the panel could
        // then never be toggled shut. Dismissal is the monitors' job instead.
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
}

// MARK: - Presentation

/// Shows and hides the panel under the status item, and owns the dismissal rules an
/// `NSMenu` used to provide for free: click anywhere else, or press Escape.
@MainActor
final class TickerPanelController {
    let contentView: TickerPanelView

    /// Called as the panel opens and closes, so the caller can start and stop the live
    /// update traffic that only matters while it is on screen.
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?

    private let panel: TickerPanel
    private var monitors: [Any] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    /// The status item the panel hangs from. Clicks inside it are left alone so the
    /// button's own action decides — dismissing here would close the panel and let the
    /// same click reopen it.
    private weak var anchorButton: NSStatusBarButton?

    init(symbols: [String]) {
        contentView = TickerPanelView(symbols: symbols)
        panel = TickerPanel(contentView: contentView)
    }

    var isVisible: Bool { panel.isVisible }

    func toggle(relativeTo button: NSStatusBarButton) {
        isVisible ? hide() : show(relativeTo: button)
    }

    func show(relativeTo button: NSStatusBarButton) {
        onOpen?()
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize
        panel.setContentSize(size)
        position(size: size, under: button)
        anchorButton = button
        // `pushOnPushOff` makes this a persistent native illuminated state rather than
        // the transient mouse-down highlight used by a momentary status button.
        button.state = .on
        panel.orderFrontRegardless()
        panel.makeKey()
        installMonitors()
    }

    func hide() {
        guard panel.isVisible else { return }
        removeMonitors()
        contentView.resetInteractionState()
        panel.orderOut(nil)
        anchorButton?.state = .off
        onClose?()
    }

    /// Hangs the sheet — not the window, which also holds the shadow and the tape's
    /// overhang — from the menu bar's bottom edge, centred on the status item and kept
    /// clear of the screen edges. The tape then sits on the seam.
    ///
    /// The bar's edge is not the button's: the button is shorter than the bar (about 7pt
    /// short on a notched display), so hanging from it pushed the sheet into the bar.
    /// The top of the screen's visible frame is the bar's bottom; when the bar auto-hides
    /// that is the screen top, and the status item's own window is the better bound.
    private func position(size: NSSize, under button: NSStatusBarButton) {
        guard let window = button.window else { return }
        let insets = LooseleafTheme.Metric.shadowInsets
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        var x = anchor.midX - size.width / 2
        var barBottom = window.frame.minY
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            let margin = LooseleafTheme.Metric.screenMargin
            x = min(max(x, visible.minX + margin - insets.left), visible.maxX - margin - size.width + insets.right)
            barBottom = min(barBottom, visible.maxY)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: barBottom + insets.top - size.height))
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        // A click on our own status item is delivered to *both* monitors — macOS owns the
        // menu bar, so the event system treats the click as having gone to another
        // application while AppKit still routes it through this process. Either monitor
        // dismissing on it would close the panel a moment before the button's action
        // reopened it, and the panel could never be toggled shut. Both must let it past.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.clickIsOnAnchor() else { return }
                self.hide()
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                // 53 = Escape.
                if event.keyCode == 53 {
                    self.hide()
                    return nil
                }
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "q" {
                    self.contentView.delegate?.panelViewDidRequestQuit(self.contentView)
                    return nil
                }
                return event
            }
            if event.window !== self.panel && event.window !== self.anchorButton?.window {
                self.hide()
            }
            return event
        }) {
            monitors.append(local)
        }

        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hide() }
            }
        )
        workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor in
                    guard let self, app != NSRunningApplication.current else { return }
                    self.hide()
                }
            }
        )
    }

    /// Whether the pointer is over the status item. A global event carries no window to
    /// compare against, so the anchor has to be recognised geometrically there.
    private func clickIsOnAnchor() -> Bool {
        guard let button = anchorButton, let window = button.window else { return false }
        return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation)
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(ws.removeObserver)
        workspaceObservers.removeAll()
    }
}
