//
//  LooseleafControls.swift
//  Tickbyte
//
//  The AppKit pieces the panel is built from: a tracked label, the sheet of paper, the
//  ink sparkline, a state tag and the pen-drawn button. The shapes come from `Ink.swift`;
//  this file only strokes and fills them. Every view keeps its marks inside its own
//  bounds, so nothing depends on a superview not clipping.
//

import AppKit

private typealias Palette = LooseleafTheme.Palette
private typealias Metric = LooseleafTheme.Metric

/// One way to put a polyline on paper: round caps and joins, a pen width and an ink.
private func stroke(_ points: [CGPoint], color: NSColor, width: CGFloat, alpha: CGFloat = 1) {
    guard points.count > 1 else { return }
    let path = NSBezierPath()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.move(to: points[0])
    points.dropFirst().forEach(path.line(to:))
    color.withAlphaComponent(alpha).setStroke()
    path.stroke()
}

private func polygon(_ points: [CGPoint]) -> NSBezierPath {
    let path = NSBezierPath()
    guard let first = points.first else { return path }
    path.move(to: first)
    points.dropFirst().forEach(path.line(to:))
    path.close()
    return path
}

private func translated(_ points: [CGPoint], by origin: CGPoint) -> [CGPoint] {
    points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
}

// MARK: - Label

/// A non-editable label that keeps its tracking and colour when the text changes.
/// `NSTextField(labelWithString:)` would drop the kerning on every assignment, and the
/// small capitals are unreadable without it.
final class InkLabel: NSTextField {
    private let tracking: CGFloat

    /// - Parameter tracking: letter spacing in em, matching the design token.
    init(font: NSFont, color: NSColor, tracking: CGFloat = 0, alignment: NSTextAlignment = .left) {
        self.tracking = tracking
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        self.font = font
        textColor = color
        self.alignment = alignment
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var text: String = "" {
        didSet { if text != oldValue { applyAttributes() } }
    }

    override var textColor: NSColor? {
        didSet { if !text.isEmpty { applyAttributes() } }
    }

    override var intrinsicContentSize: NSSize {
        let size = attributedStringValue.size()
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    private func applyAttributes() {
        guard let font, let textColor else { return }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        if tracking != 0 {
            attributes[.kern] = tracking * font.pointSize
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        attributes[.paragraphStyle] = paragraph
        attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        invalidateIntrinsicContentSize()
    }
}

// MARK: - Paper

/// A sheet of Looseleaf slip stock: torn along the top, cut on the other three sides,
/// lifted off the desk by a warm shadow and held up by a strip of masking tape that
/// reaches `tapeOverhang` above the sheet. Subviews
/// sit on the sheet; `sheetRect` is where it lies inside the view, the rest is room for
/// the shadow and the tape's overhang.
final class PaperSheetView: NSView {
    private let seed: String

    init(seed: String) {
        self.seed = seed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    var sheetRect: CGRect {
        let insets = Metric.shadowInsets
        return CGRect(
            x: insets.left,
            y: insets.top,
            width: bounds.width - insets.left - insets.right,
            height: bounds.height - insets.top - insets.bottom
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let sheet = sheetRect
        guard sheet.width > 0, sheet.height > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let random = SeededRandom(seed: seed)
        let outline = translated(Paper.outline(size: sheet.size, tornTop: true, random: random), by: sheet.origin)
        let body = polygon(outline)

        // `--ll-shadow-paper`: a tight contact shadow and a long soft one. CG shadow
        // offsets are in device space, so negative height falls downward even here.
        for (offset, blur, alpha) in [(CGFloat(1), CGFloat(1.5), CGFloat(0.2)), (8, 16, 0.18)] {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -offset), blur: blur,
                              color: Palette.shade(alpha: alpha).cgColor)
            Palette.paper.setFill()
            body.fill()
            context.restoreGState()
        }

        context.saveGState()
        body.addClip()
        Palette.paper.setFill()
        body.fill()
        for tile in LooseleafTheme.Texture.tiles {
            NSColor(patternImage: tile).setFill()
            body.fill()
        }
        context.restoreGState()

        Palette.ink.withAlphaComponent(0.16).setStroke()
        body.lineWidth = 0.6
        body.stroke()
        // The torn top catches the light along its fibres. The outline starts with the
        // top edge running left to right; it ends where x first turns back.
        var topEdge: [CGPoint] = []
        for point in outline {
            if let last = topEdge.last, point.x < last.x { break }
            topEdge.append(point)
        }
        stroke(translated(topEdge, by: CGPoint(x: 0, y: -0.6)), color: Palette.photo, width: 1.1, alpha: 0.78)

        drawTape(above: sheet, random: random.fork("tape"))
    }

    private func drawTape(above sheet: CGRect, random: SeededRandom) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = Metric.tapeSize
        context.saveGState()
        context.translateBy(x: sheet.midX, y: sheet.minY + size.height / 2 - Metric.tapeOverhang)
        context.rotate(by: -2 * .pi / 180)
        context.translateBy(x: -size.width / 2, y: -size.height / 2)

        let body = polygon(Paper.tape(size: size, random: random))
        context.saveGState()
        context.translateBy(x: 0, y: 0.7)
        Palette.shade(alpha: 0.13).setFill()
        body.fill()
        context.restoreGState()

        context.saveGState()
        body.addClip()
        Palette.kraft.withAlphaComponent(0.2).setFill()
        body.fill()
        Palette.tape.setFill()
        body.fill()
        context.restoreGState()

        for (y, color, width) in [
            (CGFloat(0.5), Palette.tapeEdge, CGFloat(0.7)),
            (size.height - 0.5, Palette.tapeEdge, 0.7),
            (1.7, Palette.photo.withAlphaComponent(0.34), 0.6),
            (size.height - 1.7, Palette.photo.withAlphaComponent(0.34), 0.6),
        ] {
            stroke([CGPoint(x: 1, y: y), CGPoint(x: size.width - 1, y: y)], color: color, width: width)
        }
        context.restoreGState()
    }
}

// MARK: - Sparkline

/// The UTC day's closes in felt-tip ink over a graphite wash, with a pencilled dash at
/// the day's open so above and below read at a glance. Heights are percent moves on a
/// scale shared with the other coin, so a quiet day looks quiet. The last print is a dot in the
/// change colour; a feed that is not live draws it as an empty pencil ring instead, and
/// a lost one is stamped NO FEED.
final class SparklineView: NSView {
    struct Content: Equatable {
        var chart: PanelSnapshot.DayChart = .loading
        var endColor: PanelText.ColorRole = .pencil
        var status: PanelText.Status = .connecting
        /// Shared by every coin's chart; nil falls back to this chart's own data.
        var scale: Sparkline.Scale?
    }

    var content = Content() {
        didSet { if content != oldValue { needsDisplay = true } }
    }

    private let seed: String

    init(seed: String) {
        self.seed = seed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Metric.chartHeight).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // Room on every side for the pen's wobble and the end dot.
        let plot = CGRect(x: 4, y: 6, width: bounds.width - 11, height: bounds.height - 12)
        switch content.chart {
        case .loading:
            drawNote(PanelText.Chart.loading)
        case .unavailable:
            drawNote(PanelText.Chart.unavailable)
        case .points(let closes):
            switch PanelText.Chart.marks(points: closes) {
            case .none:
                drawNote(PanelText.Chart.open)
            case .dot:
                // First print of the day sits on the left so the second close does not
                // jump it across the plot. No range yet, so it is vertically centred.
                drawEnd(at: CGPoint(x: plot.minX, y: plot.midY))
            case .line(let values):
                drawLine(values, in: plot)
            }
        }
        if content.status == .lost {
            drawStamp(PanelText.lostStamp)
        }
    }

    private func drawLine(_ values: [Double], in plot: CGRect) {
        guard let scale = content.scale ?? Sparkline.scale(for: [values]) else { return }
        let curve = Sparkline.smooth(Sparkline.points(values: values, scale: scale, in: plot))
        guard let first = curve.first, let last = curve.last else { return }
        let random = SeededRandom(seed: seed)

        Palette.pencilMark.withAlphaComponent(0.16).setFill()
        polygon(curve + [CGPoint(x: last.x, y: plot.maxY), CGPoint(x: first.x, y: plot.maxY)]).fill()

        // The open is the day's first close.
        for dash in Ink.dashes(along: [CGPoint(x: plot.minX, y: first.y), CGPoint(x: plot.maxX, y: first.y)],
                               on: 9, off: 6, lead: 1) {
            stroke(dash, color: Palette.pencil, width: 1.4, alpha: 0.8)
        }

        let line = Ink.wobble(curve, hand: .felt, strength: 0.22, random: random.fork("line"))
        stroke(line, color: Palette.ink, width: 1.8, alpha: 0.92)
        drawEnd(at: last)
    }

    private func drawEnd(at point: CGPoint) {
        let dot = NSBezierPath(ovalIn: CGRect(x: point.x - 2.7, y: point.y - 2.7, width: 5.4, height: 5.4))
        if content.status == .live {
            content.endColor.color.setFill()
            dot.fill()
        } else {
            Palette.pencil.setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }
    }

    private func drawNote(_ text: String) {
        let font = LooseleafTheme.hand(size: LooseleafTheme.TypeSize.label)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Palette.pencilText,
            .kern: LooseleafTheme.labelTracking * font.pointSize,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: 0, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }

    /// A rubber stamp: a heavy outer border, a fine inner one and bold capitals, inked a
    /// little unevenly — a faint second impression sits just off the first.
    private func drawStamp(_ text: String) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: 116, height: 38)
        let font = LooseleafTheme.hand(size: LooseleafTheme.TypeSize.value, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Palette.red,
            .kern: 0.08 * font.pointSize,
        ]
        let textSize = text.size(withAttributes: attributes)

        func impression(alpha: CGFloat) {
            context.saveGState()
            context.setAlpha(alpha)
            let outer = NSBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1),
                                     xRadius: 5, yRadius: 5)
            outer.lineWidth = 2
            let inner = NSBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 5.6, dy: 5.6),
                                     xRadius: 2.4, yRadius: 2.4)
            inner.lineWidth = 1.1
            Palette.red.setStroke()
            outer.stroke()
            inner.stroke()
            text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                      withAttributes: attributes)
            context.restoreGState()
        }

        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: -9 * .pi / 180)
        context.translateBy(x: -size.width / 2, y: -size.height / 2)
        context.saveGState()
        context.translateBy(x: 1.6, y: -1.3)
        impression(alpha: 0.2)
        context.restoreGState()
        impression(alpha: 0.92)
        context.restoreGState()
    }
}

// MARK: - State tag

/// The small-capitals note beside a coin's code. Connecting sits in a dashed pencil box —
/// provisional, like a pencilled note; lost is set in bold red and needs no box. Live
/// shows nothing at all.
final class StateTagView: NSView {
    private let label = InkLabel(
        font: LooseleafTheme.hand(size: LooseleafTheme.TypeSize.label),
        color: Palette.pencilText,
        tracking: LooseleafTheme.labelTracking
    )
    private var boxed = false {
        didSet { if boxed != oldValue { needsDisplay = true } }
    }
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        leading = label.leadingAnchor.constraint(equalTo: leadingAnchor)
        trailing = label.trailingAnchor.constraint(equalTo: trailingAnchor)
        NSLayoutConstraint.activate([
            leading, trailing,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Metric.tagHeight),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func update(status: PanelText.Status, text: String?) {
        isHidden = text == nil
        label.text = text ?? ""
        boxed = status == .connecting
        let inset = boxed ? Metric.tagInset : 0
        leading.constant = inset
        trailing.constant = -inset
        let lost = status == .lost
        label.font = LooseleafTheme.hand(size: LooseleafTheme.TypeSize.label, weight: lost ? .bold : .regular)
        label.textColor = lost ? Palette.red : Palette.pencilText
    }

    override func draw(_ dirtyRect: NSRect) {
        guard boxed else { return }
        var ring = Ink.roundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 3, steps: 3)
        ring.append(ring[0])
        for dash in Ink.dashes(along: ring, on: 5.5, off: 3.4) {
            stroke(dash, color: Palette.pencil, width: 1.2, alpha: 0.9)
        }
    }
}

// MARK: - Button

/// Looseleaf's outline button: a pen-drawn box on paper. Hover and keyboard focus lay a
/// highlighter wash under the label and a drop line along the bottom and right, as if
/// the box had been lifted off the page.
final class InkButton: NSControl {
    /// The pen box overshoots its corners and the drop line sits outside it, so the box
    /// is drawn inset by this much; callers align the button's edge minus this inset.
    static let overhang: CGFloat = 5

    private let label: InkLabel
    private let seed: String
    private var isLifted = false {
        didSet { if isLifted != oldValue { needsDisplay = true } }
    }

    init(title: String, seed: String) {
        self.seed = seed
        label = InkLabel(
            font: LooseleafTheme.hand(size: LooseleafTheme.TypeSize.value, weight: .bold),
            color: Palette.ink
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .none
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        label.text = title
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        // One stable tracking area follows the visible bounds automatically. Rebuilding
        // every tracking area from `updateTrackingAreas()` creates an AppKit cursor-update
        // loop and can consume an entire CPU core while the panel is open.
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: label.intrinsicContentSize.width + 2 * Metric.buttonInset + 2 * Self.overhang,
            height: Metric.buttonHeight + 2 * Self.overhang
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: Self.overhang, dy: Self.overhang)
        let radius: CGFloat = 2.5
        let random = SeededRandom(seed: seed)

        Palette.paper.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        if isLifted {
            Palette.highlighter.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: box.offsetBy(dx: 0.6, dy: 0.6), xRadius: radius, yRadius: radius).fill()
            let drop: CGFloat = 3.6 + box.height / 40
            let line = [
                CGPoint(x: box.minX + radius + drop + 2, y: box.maxY + drop),
                CGPoint(x: box.maxX + drop, y: box.maxY + drop),
                CGPoint(x: box.maxX + drop, y: box.minY + radius + drop + 2),
            ]
            stroke(Ink.wobble(line, hand: .felt, strength: 0.25, random: random.fork("drop")),
                   color: Palette.ink, width: 1.2, alpha: 0.94)
        }
        let outline = Ink.penBox(box, radius: radius, random: random)
        stroke(Ink.wobble(outline, hand: .felt, strength: 0.28, random: random.fork("pen")),
               color: Palette.ink, width: 1.7, alpha: 0.92)
    }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.charactersIgnoringModifiers == " " {
            sendAction(action, to: target)
        } else {
            super.keyDown(with: event)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { isLifted = true }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isLifted = false }
        return resigned
    }

    override func mouseEntered(with event: NSEvent) { isLifted = true }
    override func mouseExited(with event: NSEvent) {
        if window?.firstResponder !== self { isLifted = false }
    }
}

extension PanelText.ColorRole {
    var color: NSColor {
        switch self {
        case .red: return Palette.red
        case .green: return Palette.green
        case .pencil: return Palette.pencil
        }
    }
}
