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
struct PanelSnapshot {
    enum DayChart: Equatable {
        case loading
        case unavailable
        case points([Double])
    }

    struct Coin {
        let symbol: String
        /// "BTC" — the same code the menu bar shows, so the two read as one thing.
        let code: String
        let price: String
        let change: PanelText.Change
        let dayChart: DayChart
        let status: PanelText.Status
        /// Nil while live.
        let tag: String?
    }

    let coins: [Coin]
    /// One vertical scale for every coin's chart.
    let chartScale: Sparkline.Scale?
}

@MainActor
protocol TickerPanelViewDelegate: AnyObject {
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
    private let tagView = StateTagView()
    private let priceLabel = InkLabel(
        font: LooseleafTheme.hand(size: TypeSize.hero, weight: .bold),
        color: Palette.ink
    )
    private let changeLabel = InkLabel(
        font: LooseleafTheme.hand(size: TypeSize.value, weight: .bold),
        color: Palette.pencil,
        alignment: .right
    )
    private let sparkline: SparklineView

    init(symbol: String) {
        sparkline = SparklineView(seed: symbol)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        changeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        priceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let head = NSView()
        head.translatesAutoresizingMaskIntoConstraints = false
        head.addSubview(codeLabel)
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
            tagView.trailingAnchor.constraint(equalTo: head.trailingAnchor),
            tagView.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            tagView.leadingAnchor.constraint(greaterThanOrEqualTo: codeLabel.trailingAnchor, constant: 8),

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

    func update(with coin: PanelSnapshot.Coin, chartScale: Sparkline.Scale?) {
        let live = coin.status == .live
        let changeRole = PanelText.changeColorRole(coin.change.direction)
        codeLabel.text = coin.code
        tagView.update(status: coin.status, text: coin.tag)
        priceLabel.text = coin.price
        priceLabel.textColor = live ? Palette.ink : Palette.pencil
        changeLabel.text = coin.change.text
        changeLabel.textColor = live ? changeRole.color : Palette.pencil
        sparkline.content = SparklineView.Content(
            chart: coin.dayChart,
            endColor: changeRole,
            status: coin.status,
            scale: chartScale
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([coin.code, coin.price, coin.change.text, coin.tag].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - Panel content

final class TickerPanelView: NSView {
    weak var delegate: TickerPanelViewDelegate?

    private let sheet = PaperSheetView(seed: "tickbyte")
    private var coinViews: [String: CoinView] = [:]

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
            stack.setCustomSpacing(Metric.footerGap, after: last)
        }

        let quit = InkButton(title: "Quit", seed: "quit")
        quit.target = self
        quit.action = #selector(quitClicked)
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(quit)
        NSLayoutConstraint.activate([
            // The button's box sits `overhang` inside its bounds; align the box, not the view.
            quit.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: InkButton.overhang),
            quit.topAnchor.constraint(equalTo: footer.topAnchor, constant: -InkButton.overhang),
            quit.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: InkButton.overhang),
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
            coinViews[coin.symbol]?.update(with: coin, chartScale: snapshot.chartScale)
        }
    }

    // MARK: Actions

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
                return event
            }
            if event.window !== self.panel && event.window !== self.anchorButton?.window {
                self.hide()
            }
            return event
        }) {
            monitors.append(local)
        }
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
    }
}
