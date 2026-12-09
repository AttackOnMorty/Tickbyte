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

/// Builds an immutable `CGPath` from a polyline so cached controls stroke directly via
/// `CGContext` without `NSBezierPath`'s per-draw Objective-C bridge overhead.
private func makeCGPolyline(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    guard points.count > 1 else { return path }
    path.move(to: points[0])
    for i in 1..<points.count {
        path.addLine(to: points[i])
    }
    return path
}

/// Combines multiple short polylines (e.g. dashes or seams) into one `CGPath`.
private func makeCGCombinedPolylines(_ segments: [[CGPoint]]) -> CGPath {
    let path = CGMutablePath()
    for points in segments where points.count > 1 {
        path.move(to: points[0])
        for i in 1..<points.count {
            path.addLine(to: points[i])
        }
    }
    return path
}

private func strokeCGPath(
    _ path: CGPath,
    in context: CGContext,
    color: NSColor,
    width: CGFloat,
    alpha: CGFloat = 1
) {
    context.addPath(path)
    context.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
}

/// Builds a round-capped `NSBezierPath` from a polyline without per-point closure overhead.
private func polylinePath(_ points: [CGPoint], width: CGFloat = 1) -> NSBezierPath {
    let path = NSBezierPath()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    guard points.count > 1 else { return path }
    path.move(to: points[0])
    for i in 1..<points.count {
        path.line(to: points[i])
    }
    return path
}

/// Combines multiple short polylines (e.g. dashes or seams) into one `NSBezierPath` so they
/// stroke in a single CoreGraphics draw call instead of dozens.
private func combinedPolylinesPath(_ segments: [[CGPoint]], width: CGFloat = 1) -> NSBezierPath {
    let path = NSBezierPath()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    for points in segments where points.count > 1 {
        path.move(to: points[0])
        for i in 1..<points.count {
            path.line(to: points[i])
        }
    }
    return path
}

/// One way to put a polyline on paper: round caps and joins, a pen width and an ink.
private func stroke(_ points: [CGPoint], color: NSColor, width: CGFloat, alpha: CGFloat = 1) {
    guard points.count > 1 else { return }
    let path = polylinePath(points, width: width)
    color.withAlphaComponent(alpha).setStroke()
    path.stroke()
}

private func polygon(_ points: [CGPoint]) -> NSBezierPath {
    let path = NSBezierPath()
    guard let first = points.first else { return path }
    path.move(to: first)
    for i in 1..<points.count {
        path.line(to: points[i])
    }
    path.close()
    return path
}

private func translated(_ points: [CGPoint], by origin: CGPoint) -> [CGPoint] {
    points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
}

/// Applies letter spacing between characters only — never after the final glyph — so
/// centered tracked labels (`BTC`, `NO FEED`, `QUIT`) sit optically dead-center.
private func trackedAttributedString(
    _ text: String,
    font: NSFont,
    color: NSColor,
    tracking: CGFloat = 0,
    alignment: NSTextAlignment = .left
) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    let result = NSMutableAttributedString(
        string: text,
        attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
    )
    if tracking != 0, result.length > 1 {
        result.addAttribute(
            .kern,
            value: tracking * font.pointSize,
            range: NSRange(location: 0, length: result.length - 1)
        )
    }
    return result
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
        didSet {
            guard textColor != oldValue, !text.isEmpty else { return }
            applyAttributes()
        }
    }

    override var intrinsicContentSize: NSSize {
        let size = attributedStringValue.size()
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    private func applyAttributes() {
        guard let font, let textColor else { return }
        attributedStringValue = trackedAttributedString(
            text,
            font: font,
            color: textColor,
            tracking: tracking,
            alignment: alignment
        )
        invalidateIntrinsicContentSize()
    }
}

// MARK: - Rolling number

/// Single-glyph drawing view used by `RollingNumberView` so each digit gets native
/// CoreGraphics text smoothing while remaining independently animatable.
private final class GlyphView: NSView {
    var character: String = "" {
        didSet {
            if character != oldValue {
                rebuildAttributed()
                needsDisplay = true
            }
        }
    }
    var font: NSFont {
        didSet {
            rebuildAttributed()
            needsDisplay = true
        }
    }
    var textColor: NSColor {
        didSet {
            if textColor != oldValue {
                rebuildAttributed()
                needsDisplay = true
            }
        }
    }

    private var cachedAttributed: NSAttributedString

    init(character: String, font: NSFont, color: NSColor) {
        self.character = character
        self.font = font
        self.textColor = color
        self.cachedAttributed = NSAttributedString(
            string: character,
            attributes: [.font: font, .foregroundColor: color]
        )
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private func rebuildAttributed() {
        cachedAttributed = NSAttributedString(
            string: character,
            attributes: [.font: font, .foregroundColor: textColor]
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        cachedAttributed.draw(at: .zero)
    }
}

/// Renders a price or percentage whose individual changed digits roll vertically over
/// `0.18s` (up on increase, down on decrease), leaving unchanged characters stationary.
/// Respects macOS Reduce Motion and swaps instantaneously while hidden.
final class RollingNumberView: NSView {
    private let font: NSFont
    private let fontAttributes: [NSAttributedString.Key: Any]
    private let lineHeight: CGFloat
    private let referenceLabel: InkLabel
    private var slotViews: [GlyphView] = []
    private var outgoingViews: [GlyphView] = []
    private var currentText: String = ""
    private var currentNumericValue: Double?

    var textColor: NSColor {
        didSet {
            guard textColor != oldValue else { return }
            referenceLabel.textColor = textColor
            slotViews.forEach { $0.textColor = textColor }
        }
    }

    init(font: NSFont, color: NSColor, alignment: NSTextAlignment = .left) {
        self.font = font
        self.fontAttributes = [.font: font]
        self.lineHeight = ceil(("0" as NSString).size(withAttributes: [.font: font]).height)
        self.textColor = color
        self.referenceLabel = InkLabel(font: font, color: color, alignment: alignment)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = true
        referenceLabel.alphaValue = 0
        referenceLabel.setAccessibilityElement(false)
        addSubview(referenceLabel)
        NSLayoutConstraint.activate([
            referenceLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            referenceLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            referenceLabel.topAnchor.constraint(equalTo: topAnchor),
            referenceLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var firstBaselineOffsetFromTop: CGFloat { referenceLabel.firstBaselineOffsetFromTop }
    override var intrinsicContentSize: NSSize { referenceLabel.intrinsicContentSize }

    func setText(_ newText: String, numericValue: Double?, animated: Bool) {
        let oldText = currentText
        let oldValue = currentNumericValue
        currentText = newText
        currentNumericValue = numericValue

        guard oldText != newText else { return }

        referenceLabel.text = newText
        invalidateIntrinsicContentSize()

        let shouldAnimate = animated
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && window?.isVisible == true

        guard shouldAnimate,
              let transition = PanelText.NumberRoll.transition(
                  from: oldText,
                  oldValue: oldValue,
                  to: newText,
                  newValue: numericValue
              ) else {
            rebuildSlots(for: newText)
            return
        }

        let frames = glyphFrames(for: newText)
        guard frames.count == slotViews.count else {
            rebuildSlots(for: newText)
            return
        }

        clearOutgoing()
        let oldChars = Array(oldText)
        let newChars = Array(newText)
        let changedSet = Set(transition.changedIndices)
        let travel = ceil(font.pointSize * 0.55)
        let outgoingShift: CGFloat = transition.direction == .up ? -travel : travel
        let incomingStart: CGFloat = transition.direction == .up ? travel : -travel

        var spawnedOutgoing: [(GlyphView, CGRect)] = []
        var animatedIncoming: [(GlyphView, CGRect)] = []

        for index in newChars.indices {
            let slot = slotViews[index]
            let targetFrame = frames[index]
            if changedSet.contains(index) {
                let outgoing = GlyphView(character: String(oldChars[index]), font: font, color: textColor)
                outgoing.frame = slot.frame
                outgoing.alphaValue = 1
                addSubview(outgoing)
                outgoingViews.append(outgoing)
                spawnedOutgoing.append((outgoing, targetFrame.offsetBy(dx: 0, dy: outgoingShift)))

                slot.character = String(newChars[index])
                slot.textColor = textColor
                slot.frame = targetFrame.offsetBy(dx: 0, dy: incomingStart)
                slot.alphaValue = 0
                animatedIncoming.append((slot, targetFrame))
            } else {
                slot.character = String(newChars[index])
                slot.textColor = textColor
                slot.frame = targetFrame
                slot.alphaValue = 1
            }
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = LooseleafTheme.Motion.numberRollDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            context.allowsImplicitAnimation = true
            for (outgoing, endFrame) in spawnedOutgoing {
                outgoing.animator().frame = endFrame
                outgoing.animator().alphaValue = 0
            }
            for (incoming, endFrame) in animatedIncoming {
                incoming.animator().frame = endFrame
                incoming.animator().alphaValue = 1
            }
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                for (outgoing, _) in spawnedOutgoing {
                    outgoing.removeFromSuperview()
                    self?.outgoingViews.removeAll { $0 === outgoing }
                }
            }
        })
    }

    private func rebuildSlots(for text: String) {
        clearOutgoing()
        let chars = Array(text)
        let frames = glyphFrames(for: text)

        if chars.count == slotViews.count {
            // Reuse existing GlyphViews in place to avoid tearing down and recreating
            // layer-backed subviews on every non-animated update.
            for index in chars.indices {
                let view = slotViews[index]
                view.character = String(chars[index])
                view.textColor = textColor
                view.frame = frames[index]
                view.alphaValue = 1
            }
            return
        }

        slotViews.forEach { $0.removeFromSuperview() }
        slotViews.removeAll(keepingCapacity: true)

        for (index, ch) in chars.enumerated() {
            let view = GlyphView(character: String(ch), font: font, color: textColor)
            view.frame = frames[index]
            addSubview(view)
            slotViews.append(view)
        }
    }

    private func clearOutgoing() {
        guard !outgoingViews.isEmpty else { return }
        outgoingViews.forEach { $0.removeFromSuperview() }
        outgoingViews.removeAll(keepingCapacity: true)
    }

    /// Computes per-character frames in a single CoreText `CTLine` pass instead of
    /// O(N^2) prefix `NSString.size(withAttributes:)` measurements.
    private func glyphFrames(for text: String) -> [CGRect] {
        guard !text.isEmpty else { return [] }
        let attributed = NSAttributedString(string: text, attributes: fontAttributes)
        let line = CTLineCreateWithAttributedString(attributed)
        var frames: [CGRect] = []
        frames.reserveCapacity(text.count)

        var utf16Offset = 0
        var startX: CGFloat = 0
        for ch in text {
            let nextOffset = utf16Offset + ch.utf16.count
            let endX = CTLineGetOffsetForStringIndex(line, nextOffset, nil)
            let width = max(ceil(endX - startX), 1)
            frames.append(CGRect(x: startX, y: 0, width: width, height: lineHeight))
            startX = endX
            utf16Offset = nextOffset
        }
        return frames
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
    private var cachedImage: NSImage?
    private var cachedSize: CGSize = .zero
    private var cachedScale: CGFloat = 0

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
        let deviceScale = max(1, round(abs(context.convertToDeviceSpace(CGSize(width: 1, height: 1)).width)))

        if cachedImage == nil || cachedSize != bounds.size || cachedScale != deviceScale {
            cachedImage = renderSheetImage(boundsSize: bounds.size, scale: deviceScale)
            cachedSize = bounds.size
            cachedScale = deviceScale
        }
        cachedImage?.draw(in: bounds)
    }

    /// Rasterizes the static torn paper sheet (dual Gaussian shadows, 3 tiled grain layers,
    /// torn top-edge highlight, and masking tape) once per `(size, scale)` so panel ticks
    /// and animations blit a cached Retina image in <0.1 ms instead of re-blurring at ~11 ms.
    private func renderSheetImage(boundsSize: CGSize, scale: CGFloat) -> NSImage? {
        let pxW = Int(ceil(boundsSize.width * scale))
        let pxH = Int(ceil(boundsSize.height * scale))
        guard pxW > 0, pxH > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pxW,
                  pixelsHigh: pxH,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ) else {
            return nil
        }
        rep.size = boundsSize

        NSGraphicsContext.saveGraphicsState()
        guard let rawCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        let cg = rawCtx.cgContext
        cg.translateBy(x: 0, y: boundsSize.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        drawSheetContents(in: cg)
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: boundsSize)
        image.addRepresentation(rep)
        return image
    }

    private func drawSheetContents(in context: CGContext) {
        let sheet = sheetRect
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
        for patternColor in LooseleafTheme.Texture.patternColors {
            patternColor.setFill()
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
        if topEdge.count > 2 {
            stroke(translated(Array(topEdge.dropFirst().dropLast()), by: CGPoint(x: 0, y: -0.6)),
                   color: Palette.photo, width: 1.1, alpha: 0.78)
        }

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

    private struct CachedImage {
        let content: Content
        let size: CGSize
        let scale: CGFloat
        let image: NSImage
    }

    private let seed: String
    private var cachedImage: CachedImage?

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
        guard bounds.width > 0, bounds.height > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let deviceScale = max(1, round(abs(context.convertToDeviceSpace(CGSize(width: 1, height: 1)).width)))

        if let cached = cachedImage,
           cached.content == content,
           cached.size == bounds.size,
           cached.scale == deviceScale {
            cached.image.draw(in: bounds)
            return
        }

        if let rendered = renderChartImage(size: bounds.size, scale: deviceScale) {
            cachedImage = CachedImage(content: content, size: bounds.size, scale: deviceScale, image: rendered)
            rendered.draw(in: bounds)
        } else {
            drawChartContents(in: context)
        }
    }

    private func renderChartImage(size: CGSize, scale: CGFloat) -> NSImage? {
        let pxW = Int(ceil(size.width * scale))
        let pxH = Int(ceil(size.height * scale))
        guard pxW > 0, pxH > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pxW,
                  pixelsHigh: pxH,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ) else {
            return nil
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        guard let rawCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        let cg = rawCtx.cgContext
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        drawChartContents(in: cg)
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private func drawChartContents(in context: CGContext) {
        // Align the left edge with the coin text and leave room on the right for the end dot.
        let plot = CGRect(x: 1, y: 6, width: bounds.width - 4.5, height: bounds.height - 12)
        switch content.chart {
        case .loading:
            if content.status != .lost { drawNote(PanelText.Chart.loading) }
        case .unavailable:
            if content.status != .lost { drawNote(PanelText.Chart.unavailable) }
        case .points(let closes):
            switch PanelText.Chart.marks(points: closes) {
            case .none:
                if content.status != .lost { drawNote(PanelText.Chart.open) }
            case .dot:
                // First print of the day sits on the left so the second close does not
                // jump it across the plot. No range yet, so it is vertically centred.
                drawEnd(at: CGPoint(x: plot.minX, y: plot.midY))
            case .line(let values):
                drawLine(values, in: plot, context: context)
            }
        }
        if content.status == .lost {
            drawStamp(PanelText.lostStamp)
        }
    }

    private func drawLine(_ values: [Double], in plot: CGRect, context: CGContext) {
        guard let scale = content.scale ?? Sparkline.scale(for: [values]) else { return }
        let rawPoints = Sparkline.points(values: values, scale: scale, in: plot)
        // Skip 3x cubic subdivision once sample spacing is already denser than ~3pt
        // (`Ink.wobble` resamples at 1.8pt anyway), cutting polygon vertices by 3x on full-day charts.
        let curve = rawPoints.count < 80 ? Sparkline.smooth(rawPoints) : rawPoints
        guard let first = curve.first, let last = curve.last else { return }
        let random = SeededRandom(seed: seed)

        let fillPath = CGMutablePath()
        fillPath.move(to: first)
        for i in 1..<curve.count {
            fillPath.addLine(to: curve[i])
        }
        fillPath.addLine(to: CGPoint(x: last.x, y: plot.maxY))
        fillPath.addLine(to: CGPoint(x: first.x, y: plot.maxY))
        fillPath.closeSubpath()

        let dashes = Ink.dashes(
            along: [CGPoint(x: plot.minX, y: first.y), CGPoint(x: plot.maxX, y: first.y)],
            on: 9, off: 6, lead: 1
        )
        let dashesPath = makeCGCombinedPolylines(dashes)

        let wobbled = Ink.wobble(curve, hand: .felt, strength: 0.22, random: random.fork("line"))
        let linePath = makeCGPolyline(wobbled)

        let live = content.status == .live
        context.addPath(fillPath)
        context.setFillColor(Palette.pencilMark.withAlphaComponent(live ? 0.16 : 0.09).cgColor)
        context.fillPath()

        // The open is the day's first close — all dashes stroked in one draw call.
        strokeCGPath(dashesPath, in: context, color: Palette.pencil, width: 1.4, alpha: live ? 0.8 : 0.45)

        strokeCGPath(
            linePath,
            in: context,
            color: live ? Palette.ink : Palette.pencil,
            width: live ? 1.8 : 1.5,
            alpha: live ? 0.92 : 0.5
        )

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
        let attributed = trackedAttributedString(
            text,
            font: font,
            color: Palette.pencilText,
            tracking: LooseleafTheme.labelTracking
        )
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: 0, y: bounds.midY - size.height / 2))
    }

    /// A rubber stamp: a heavy outer border, a fine inner one and bold capitals, inked a
    /// little unevenly — a faint second impression sits just off the first.
    private func drawStamp(_ text: String) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: 116, height: 38)
        let font = LooseleafTheme.hand(size: LooseleafTheme.TypeSize.value, weight: .bold)
        let attributed = trackedAttributedString(text, font: font, color: Palette.red, tracking: 0.08)
        let textSize = attributed.size()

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
            attributed.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2))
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
    private var lastStatus: PanelText.Status?
    private var lastText: String?
    private var cachedBoxSize: CGSize = .zero
    private var cachedBoxPath: NSBezierPath?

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
        guard status != lastStatus || text != lastText else { return }
        lastStatus = status
        lastText = text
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
        if cachedBoxPath == nil || cachedBoxSize != bounds.size {
            var ring = Ink.roundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 3, steps: 3)
            ring.append(ring[0])
            cachedBoxPath = combinedPolylinesPath(Ink.dashes(along: ring, on: 5.5, off: 3.4), width: 1.2)
            cachedBoxSize = bounds.size
        }
        Palette.pencil.withAlphaComponent(0.9).setStroke()
        cachedBoxPath?.stroke()
    }
}

// MARK: - Separator

/// Looseleaf's pencilled horizontal rule (`separator-ink.ts`): a quiet wobbled pencil
/// line separating the market data from the footer controls.
final class InkSeparator: NSView {
    private let seed: String
    private var cachedSize: CGSize = .zero
    private var cachedPath: NSBezierPath?

    init(seed: String) {
        self.seed = seed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 4).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4 else { return }
        if cachedPath == nil || cachedSize != bounds.size {
            let y = bounds.midY
            let line = [CGPoint(x: 1, y: y), CGPoint(x: bounds.width - 1, y: y)]
            let wobbled = Ink.wobble(line, hand: .felt, strength: 0.3, random: SeededRandom(seed: seed))
            cachedPath = polylinePath(wobbled, width: 1.0)
            cachedSize = bounds.size
        }
        Palette.pencilMark.withAlphaComponent(0.55).setStroke()
        cachedPath?.stroke()
    }
}

// MARK: - Toggle group

private final class InkToggleOptionAccessibilityElement: NSAccessibilityElement {
    private weak var group: InkToggleGroup?
    private let index: Int

    init(group: InkToggleGroup, index: Int) {
        self.group = group
        self.index = index
        super.init()
        setAccessibilityRole(.radioButton)
        setAccessibilityParent(group)
    }

    override func accessibilityTitle() -> String? {
        group?.optionTitle(at: index)
    }

    override func accessibilityValue() -> Any? {
        guard let group else { return 0 }
        return group.selectedIndex == index ? 1 : 0
    }

    override func accessibilityFrame() -> NSRect {
        group?.screenRectForSegment(at: index) ?? .zero
    }

    override func accessibilityPerformPress() -> Bool {
        guard let group else { return false }
        group.selectFromAccessibility(index: index)
        return true
    }
}

/// Looseleaf's joined outline `ToggleGroup` (`toggle-group-ink.ts` + `toggle-ink.ts`):
/// one continuous hand-drawn box divided by soft pencil seams, with a highlighter wash
/// marking the active choice.
final class InkToggleGroup: NSControl {
    static let overhang: CGFloat = 5

    struct Option {
        let title: String
    }

    var onSelect: ((Int) -> Void)?

    var selectedIndex: Int {
        didSet {
            guard selectedIndex != oldValue else { return }
            updateAccessibility()
            needsDisplay = true
        }
    }

    private struct CachedGeometry {
        let box: CGRect
        let rects: [CGRect]
        let seamsPath: CGPath
        let outlinePath: CGPath
        let focusPath: CGPath
    }

    private let options: [Option]
    private let seed: String
    private let labelFont = LooseleafTheme.hand(size: LooseleafTheme.TypeSize.label, weight: .bold)
    private let cachedSegmentWidths: [CGFloat]
    private let cachedSelectedTitles: [(attributed: NSAttributedString, size: NSSize)]
    private let cachedUnselectedTitles: [(attributed: NSAttributedString, size: NSSize)]
    private var cachedGeometry: CachedGeometry?
    private var hoveredIndex: Int? {
        didSet { if hoveredIndex != oldValue { needsDisplay = true } }
    }
    private var pressedIndex: Int? {
        didSet { if pressedIndex != oldValue { needsDisplay = true } }
    }
    private var trackingIndex: Int?
    private var isFocused = false {
        didSet { if isFocused != oldValue { needsDisplay = true } }
    }
    private lazy var optionAccessibilityElements: [InkToggleOptionAccessibilityElement] =
        options.indices.map { InkToggleOptionAccessibilityElement(group: self, index: $0) }

    init(options: [Option], selectedIndex: Int, seed: String) {
        self.options = options
        self.selectedIndex = max(0, min(selectedIndex, max(0, options.count - 1)))
        self.seed = seed
        let font = LooseleafTheme.hand(size: LooseleafTheme.TypeSize.label, weight: .bold)
        let selected = options.map { option -> (NSAttributedString, NSSize) in
            let attr = trackedAttributedString(option.title, font: font, color: Palette.ink, tracking: LooseleafTheme.labelTracking)
            return (attr, attr.size())
        }
        let unselected = options.map { option -> (NSAttributedString, NSSize) in
            let attr = trackedAttributedString(option.title, font: font, color: Palette.pencilText, tracking: LooseleafTheme.labelTracking)
            return (attr, attr.size())
        }
        self.cachedSelectedTitles = selected
        self.cachedUnselectedTitles = unselected
        self.cachedSegmentWidths = selected.map { ceil($0.1.width) + 2 * Metric.toggleSegmentInset }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .none
        setAccessibilityRole(.radioGroup)
        updateAccessibility()
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func resetInteractionState() {
        hoveredIndex = nil
        pressedIndex = nil
        trackingIndex = nil
    }

    fileprivate func optionTitle(at index: Int) -> String? {
        guard index >= 0, index < options.count else { return nil }
        return options[index].title
    }

    fileprivate func screenRectForSegment(at index: Int) -> NSRect {
        let box = bounds.insetBy(dx: Self.overhang, dy: Self.overhang)
        let rects = segmentRects(in: box)
        guard index >= 0, index < rects.count, let window else { return .zero }
        return window.convertToScreen(convert(rects[index], to: nil))
    }

    fileprivate func selectFromAccessibility(index: Int) {
        select(index)
    }

    override func accessibilityChildren() -> [Any]? {
        optionAccessibilityElements
    }

    override var intrinsicContentSize: NSSize {
        let totalWidth = cachedSegmentWidths.reduce(0, +)
        return NSSize(
            width: totalWidth + 2 * Self.overhang,
            height: Metric.toggleHeight + 2 * Self.overhang
        )
    }

    private func segmentRects(in box: CGRect) -> [CGRect] {
        let widths = cachedSegmentWidths
        let total = widths.reduce(0, +)
        guard total > 0 else { return [] }
        let scale = box.width / total
        var rects: [CGRect] = []
        rects.reserveCapacity(widths.count)
        var x = box.minX
        for (index, width) in widths.enumerated() {
            let w = index == widths.count - 1 ? (box.maxX - x) : (width * scale)
            rects.append(CGRect(x: x, y: box.minY, width: w, height: box.height))
            x += w
        }
        return rects
    }

    private func resolvedGeometry(for box: CGRect) -> CachedGeometry {
        if let cached = cachedGeometry, cached.box == box {
            return cached
        }
        let radius: CGFloat = 2.5
        let random = SeededRandom(seed: seed)
        let rects = segmentRects(in: box)

        var seamSegments: [[CGPoint]] = []
        for index in 1..<rects.count {
            let x = rects[index].minX
            let seam = [CGPoint(x: x, y: box.minY + 2), CGPoint(x: x, y: box.maxY - 2)]
            seamSegments.append(Ink.wobble(seam, hand: .felt, strength: 0.18, random: random.fork("seam-\(index)")))
        }
        let seamsPath = makeCGCombinedPolylines(seamSegments)

        let outline = Ink.penBox(box, radius: radius, random: random)
        let outlinePath = makeCGPolyline(
            Ink.wobble(outline, hand: .felt, strength: 0.25, random: random.fork("pen"))
        )

        let focusBox = box.insetBy(dx: -2.4, dy: -2.4)
        let ring = Ink.penBox(focusBox, radius: radius + 1.2, random: random.fork("focus"))
        let focusPath = makeCGPolyline(
            Ink.wobble(ring, hand: .felt, strength: 0.2, random: random.fork("focus-wobble"))
        )

        let geom = CachedGeometry(
            box: box,
            rects: rects,
            seamsPath: seamsPath,
            outlinePath: outlinePath,
            focusPath: focusPath
        )
        cachedGeometry = geom
        return geom
    }

    private func segmentIndex(at point: CGPoint) -> Int? {
        let box = bounds.insetBy(dx: Self.overhang, dy: Self.overhang)
        guard box.contains(point) else { return nil }
        for (index, rect) in resolvedGeometry(for: box).rects.enumerated() {
            if rect.contains(point) { return index }
        }
        return nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds.insetBy(dx: Self.overhang, dy: Self.overhang), cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: Self.overhang, dy: Self.overhang)
        guard box.width > 0, box.height > 0, !options.isEmpty else { return }
        let radius: CGFloat = 2.5
        let geom = resolvedGeometry(for: box)
        let rects = geom.rects

        Palette.paper.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()

        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: max(1, radius - 0.5), yRadius: max(1, radius - 0.5)).addClip()

            if let hovered = hoveredIndex, hovered != selectedIndex, hovered < rects.count {
                Palette.highlighter.withAlphaComponent(0.34).setFill()
                NSBezierPath(roundedRect: rects[hovered].insetBy(dx: 1.0, dy: 1.0), xRadius: 1.5, yRadius: 1.5).fill()
            }

            if selectedIndex >= 0, selectedIndex < rects.count {
                Palette.highlighter.withAlphaComponent(0.82).setFill()
                NSBezierPath(roundedRect: rects[selectedIndex].insetBy(dx: 1.0, dy: 1.0), xRadius: 1.5, yRadius: 1.5).fill()
            }

            if let pressed = pressedIndex, pressed < rects.count {
                Palette.marker.withAlphaComponent(0.28).setFill()
                NSBezierPath(roundedRect: rects[pressed].insetBy(dx: 1.0, dy: 1.0), xRadius: 1.5, yRadius: 1.5).fill()
            }
            context.restoreGState()
        }

        if let context = NSGraphicsContext.current?.cgContext {
            // Looseleaf `seam` between joined segments.
            strokeCGPath(geom.seamsPath, in: context, color: Palette.pencil, width: 1.0, alpha: 0.55)
            strokeCGPath(geom.outlinePath, in: context, color: Palette.ink, width: 1.5, alpha: 0.92)
            if isFocused {
                strokeCGPath(geom.focusPath, in: context, color: Palette.focus, width: 1.3, alpha: 0.85)
            }
        }

        for (index, rect) in rects.enumerated() {
            let isSelected = index == selectedIndex
            let (attributed, size) = isSelected ? cachedSelectedTitles[index] : cachedUnselectedTitles[index]
            let sink: CGFloat = pressedIndex == index ? 0.7 : 0
            attributed.draw(
                at: CGPoint(
                    x: rect.midX - size.width / 2,
                    y: rect.midY - size.height / 2 + sink
                )
            )
        }
    }

    override func mouseMoved(with event: NSEvent) {
        hoveredIndex = segmentIndex(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hoveredIndex = segmentIndex(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
    }

    override func mouseDown(with event: NSEvent) {
        let index = segmentIndex(at: convert(event.locationInWindow, from: nil))
        trackingIndex = index
        pressedIndex = index
    }

    override func mouseDragged(with event: NSEvent) {
        guard let trackingIndex else { return }
        let current = segmentIndex(at: convert(event.locationInWindow, from: nil))
        pressedIndex = current == trackingIndex ? trackingIndex : nil
    }

    override func mouseUp(with event: NSEvent) {
        let current = segmentIndex(at: convert(event.locationInWindow, from: nil))
        let targetIndex = trackingIndex
        trackingIndex = nil
        pressedIndex = nil
        if let index = targetIndex, current == index {
            select(index)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard !options.isEmpty else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123, 126: // Left / Up arrow
            select((selectedIndex - 1 + options.count) % options.count)
        case 124, 125: // Right / Down arrow
            select((selectedIndex + 1) % options.count)
        default:
            super.keyDown(with: event)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { isFocused = true }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isFocused = false }
        return resigned
    }

    private func select(_ index: Int) {
        guard index >= 0, index < options.count, index != selectedIndex else { return }
        selectedIndex = index
        onSelect?(index)
    }

    private func updateAccessibility() {
        guard selectedIndex >= 0, selectedIndex < options.count else { return }
        setAccessibilityLabel("Menu bar display")
        setAccessibilityValue(options[selectedIndex].title)
    }
}

// MARK: - Button

/// Looseleaf's outline button: a pen-drawn box on paper. Hover lays a highlighter wash
/// under the label and a drop line along the bottom and right; pressing sinks the button
/// into the paper with a warm marker wash and confirms on release; keyboard focus draws
/// a blue-ink focus ring.
final class InkButton: NSControl {
    /// The pen box overshoots its corners and the drop line sits outside it, so the box
    /// is drawn inset by this much; callers align the button's edge minus this inset.
    static let overhang: CGFloat = 6

    enum Style {
        /// Standard outline button (14pt bold ink).
        case outline
        /// Calmer secondary action (10pt bold tracked pencil-ink, lifts to full ink on hover).
        case quiet
    }

    private struct CachedPaths {
        let box: CGRect
        let outlinePath: CGPath
        let dropPath: CGPath
        let focusPath: CGPath
    }

    private let style: Style
    private let label: InkLabel
    private let seed: String
    private var labelCenterY: NSLayoutConstraint!
    private var cachedPaths: CachedPaths?
    private var isHovered = false {
        didSet {
            if isHovered != oldValue {
                updateLabelColor()
                needsDisplay = true
            }
        }
    }
    private var isPressed = false {
        didSet {
            if isPressed != oldValue {
                labelCenterY.constant = isPressed ? 1 : 0
                updateLabelColor()
                needsDisplay = true
            }
        }
    }
    private var isTrackingPress = false
    private var isFocused = false {
        didSet {
            if isFocused != oldValue {
                updateLabelColor()
                needsDisplay = true
            }
        }
    }

    init(title: String, seed: String, style: Style = .outline) {
        self.style = style
        self.seed = seed
        switch style {
        case .outline:
            label = InkLabel(
                font: LooseleafTheme.hand(size: LooseleafTheme.TypeSize.value, weight: .bold),
                color: Palette.ink
            )
        case .quiet:
            label = InkLabel(
                font: LooseleafTheme.hand(size: LooseleafTheme.TypeSize.label, weight: .bold),
                color: Palette.pencilText,
                tracking: LooseleafTheme.labelTracking
            )
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .none
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        label.text = title
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)
        labelCenterY = label.centerYAnchor.constraint(equalTo: centerYAnchor)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            labelCenterY,
        ])
        // One stable tracking area follows the visible bounds automatically. Rebuilding
        // every tracking area from `updateTrackingAreas()` creates an AppKit cursor-update
        // loop and can consume an entire CPU core while the panel is open.
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var hitBox: CGRect {
        bounds.insetBy(dx: Self.overhang, dy: Self.overhang)
    }

    func resetInteractionState() {
        isHovered = false
        isPressed = false
        isTrackingPress = false
    }

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: label.intrinsicContentSize.width + 2 * Metric.buttonInset + 2 * Self.overhang,
            height: Metric.buttonHeight + 2 * Self.overhang
        )
    }

    override func resetCursorRects() {
        addCursorRect(hitBox, cursor: .pointingHand)
    }

    override func accessibilityPerformPress() -> Bool {
        sendAction(action, to: target)
        return true
    }

    private func updateLabelColor() {
        guard style == .quiet else { return }
        label.textColor = (isHovered || isPressed || isFocused) ? Palette.ink : Palette.pencilText
    }

    private func resolvedPaths(for box: CGRect) -> CachedPaths {
        if let cached = cachedPaths, cached.box == box {
            return cached
        }
        let radius: CGFloat = 2.5
        let random = SeededRandom(seed: seed)
        let drop: CGFloat = 3.6 + box.height / 40
        let dropLine = [
            CGPoint(x: box.minX + radius + drop + 2, y: box.maxY + drop),
            CGPoint(x: box.maxX + drop, y: box.maxY + drop),
            CGPoint(x: box.maxX + drop, y: box.minY + radius + drop + 2),
        ]
        let dropPath = makeCGPolyline(
            Ink.wobble(dropLine, hand: .felt, strength: 0.25, random: random.fork("drop"))
        )
        let outline = Ink.penBox(box, radius: radius, random: random)
        let outlinePath = makeCGPolyline(
            Ink.wobble(outline, hand: .felt, strength: 0.26, random: random.fork("pen"))
        )
        let focusBox = box.insetBy(dx: -2.4, dy: -2.4)
        let ring = Ink.penBox(focusBox, radius: radius + 1.2, random: random.fork("focus"))
        let focusPath = makeCGPolyline(
            Ink.wobble(ring, hand: .felt, strength: 0.2, random: random.fork("focus-wobble"))
        )
        let paths = CachedPaths(box: box, outlinePath: outlinePath, dropPath: dropPath, focusPath: focusPath)
        cachedPaths = paths
        return paths
    }

    override func draw(_ dirtyRect: NSRect) {
        let baseBox = hitBox
        let box = isPressed ? baseBox.offsetBy(dx: 0, dy: 1) : baseBox
        let radius: CGFloat = 2.5
        let paths = resolvedPaths(for: box)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        Palette.paper.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        if isPressed {
            Palette.marker.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: box.offsetBy(dx: 0.4, dy: 0.4), xRadius: radius, yRadius: radius).fill()
        } else if isHovered {
            Palette.highlighter.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: radius, yRadius: radius).fill()
            strokeCGPath(paths.dropPath, in: context, color: Palette.ink, width: 1.2, alpha: 0.94)
        }
        let activeStroke = isHovered || isPressed || isFocused
        let strokeColor: NSColor
        let strokeWidth: CGFloat
        let strokeAlpha: CGFloat
        switch style {
        case .outline:
            strokeColor = Palette.ink
            strokeWidth = 1.6
            strokeAlpha = 0.92
        case .quiet:
            strokeColor = activeStroke ? Palette.ink : Palette.pencil
            strokeWidth = activeStroke ? 1.4 : 1.2
            strokeAlpha = activeStroke ? 0.92 : 0.72
        }
        strokeCGPath(paths.outlinePath, in: context, color: strokeColor, width: strokeWidth, alpha: strokeAlpha)
        if isFocused {
            strokeCGPath(paths.focusPath, in: context, color: Palette.focus, width: 1.3, alpha: 0.85)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        isHovered = hitBox.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = hitBox.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        let inside = hitBox.contains(convert(event.locationInWindow, from: nil))
        isTrackingPress = inside
        isPressed = inside
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingPress else { return }
        isPressed = hitBox.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let shouldFire = isTrackingPress && isPressed && hitBox.contains(convert(event.locationInWindow, from: nil))
        isTrackingPress = false
        isPressed = false
        if shouldFire {
            sendAction(action, to: target)
        }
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
        if accepted { isFocused = true }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isFocused = false }
        return resigned
    }
}

// MARK: - Color scheme button

/// A compact square Looseleaf button displaying two hand-drawn up/down arrows coloured
/// in the active advance/decline palette (green-up/red-down vs red-up/green-down).
final class InkColorSchemeButton: NSControl {
    static let overhang: CGFloat = 6

    var scheme: PanelText.ChangeColorScheme {
        didSet {
            guard scheme != oldValue else { return }
            updateAccessibility()
            needsDisplay = true
        }
    }

    private struct CachedPaths {
        let box: CGRect
        let outlinePath: CGPath
        let dropPath: CGPath
        let focusPath: CGPath
        let upArrowPath: CGPath
        let downArrowPath: CGPath
    }

    private let seed: String
    private var cachedPaths: CachedPaths?
    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    private var isPressed = false {
        didSet { if isPressed != oldValue { needsDisplay = true } }
    }
    private var isTrackingPress = false
    private var isFocused = false {
        didSet { if isFocused != oldValue { needsDisplay = true } }
    }

    init(scheme: PanelText.ChangeColorScheme = .greenUp, seed: String = "color-scheme") {
        self.scheme = scheme
        self.seed = seed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .none
        setAccessibilityRole(.button)
        updateAccessibility()
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var hitBox: CGRect {
        bounds.insetBy(dx: Self.overhang, dy: Self.overhang)
    }

    func resetInteractionState() {
        isHovered = false
        isPressed = false
        isTrackingPress = false
    }

    override var intrinsicContentSize: NSSize {
        let side = Metric.buttonHeight + 2 * Self.overhang
        return NSSize(width: side, height: side)
    }

    override func resetCursorRects() {
        addCursorRect(hitBox, cursor: .pointingHand)
    }

    override func accessibilityPerformPress() -> Bool {
        sendAction(action, to: target)
        return true
    }

    private func updateAccessibility() {
        toolTip = scheme.tooltip
        setAccessibilityLabel("Change color convention")
        setAccessibilityValue(scheme.accessibilityDescription)
    }

    private func resolvedPaths(for box: CGRect) -> CachedPaths {
        if let cached = cachedPaths, cached.box == box {
            return cached
        }
        let radius: CGFloat = 2.5
        let random = SeededRandom(seed: seed)
        let drop: CGFloat = 3.6 + box.height / 40
        let dropLine = [
            CGPoint(x: box.minX + radius + drop + 2, y: box.maxY + drop),
            CGPoint(x: box.maxX + drop, y: box.maxY + drop),
            CGPoint(x: box.maxX + drop, y: box.minY + radius + drop + 2),
        ]
        let dropPath = makeCGPolyline(
            Ink.wobble(dropLine, hand: .felt, strength: 0.25, random: random.fork("drop"))
        )
        let outline = Ink.penBox(box, radius: radius, random: random)
        let outlinePath = makeCGPolyline(
            Ink.wobble(outline, hand: .felt, strength: 0.24, random: random.fork("pen"))
        )
        let focusBox = box.insetBy(dx: -2.4, dy: -2.4)
        let ring = Ink.penBox(focusBox, radius: radius + 1.2, random: random.fork("focus"))
        let focusPath = makeCGPolyline(
            Ink.wobble(ring, hand: .felt, strength: 0.2, random: random.fork("focus-wobble"))
        )
        let upCenter = CGPoint(x: box.midX - 4.2, y: box.midY - 0.5)
        let downCenter = CGPoint(x: box.midX + 4.2, y: box.midY + 0.5)
        let upArrowPath = makeCGPolyline([
            CGPoint(x: upCenter.x - 3.0, y: upCenter.y + 2.2),
            CGPoint(x: upCenter.x, y: upCenter.y - 2.6),
            CGPoint(x: upCenter.x + 3.0, y: upCenter.y + 2.2),
        ])
        let downArrowPath = makeCGPolyline([
            CGPoint(x: downCenter.x - 3.0, y: downCenter.y - 2.2),
            CGPoint(x: downCenter.x, y: downCenter.y + 2.6),
            CGPoint(x: downCenter.x + 3.0, y: downCenter.y - 2.2),
        ])
        let paths = CachedPaths(
            box: box,
            outlinePath: outlinePath,
            dropPath: dropPath,
            focusPath: focusPath,
            upArrowPath: upArrowPath,
            downArrowPath: downArrowPath
        )
        cachedPaths = paths
        return paths
    }

    override func draw(_ dirtyRect: NSRect) {
        let baseBox = hitBox
        let box = isPressed ? baseBox.offsetBy(dx: 0, dy: 1) : baseBox
        let radius: CGFloat = 2.5
        let paths = resolvedPaths(for: box)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        Palette.paper.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        if isPressed {
            Palette.marker.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: box.offsetBy(dx: 0.4, dy: 0.4), xRadius: radius, yRadius: radius).fill()
        } else if isHovered {
            Palette.highlighter.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: radius, yRadius: radius).fill()
            strokeCGPath(paths.dropPath, in: context, color: Palette.ink, width: 1.2, alpha: 0.94)
        }

        let active = isHovered || isPressed || isFocused
        strokeCGPath(
            paths.outlinePath,
            in: context,
            color: active ? Palette.ink : Palette.pencil,
            width: active ? 1.4 : 1.2,
            alpha: active ? 0.92 : 0.72
        )

        if isFocused {
            strokeCGPath(paths.focusPath, in: context, color: Palette.focus, width: 1.3, alpha: 0.85)
        }

        // Two crisp hand-drawn chevrons: left-up (advance) and right-down (decline).
        let upColor = scheme == .greenUp ? Palette.green : Palette.red
        let downColor = scheme == .greenUp ? Palette.red : Palette.green
        strokeCGPath(paths.upArrowPath, in: context, color: upColor, width: 1.9, alpha: 0.95)
        strokeCGPath(paths.downArrowPath, in: context, color: downColor, width: 1.9, alpha: 0.95)
    }

    override func mouseMoved(with event: NSEvent) {
        isHovered = hitBox.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = hitBox.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        let inside = hitBox.contains(convert(event.locationInWindow, from: nil))
        isTrackingPress = inside
        isPressed = inside
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingPress else { return }
        isPressed = hitBox.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let shouldFire = isTrackingPress && isPressed && hitBox.contains(convert(event.locationInWindow, from: nil))
        isTrackingPress = false
        isPressed = false
        if shouldFire {
            sendAction(action, to: target)
        }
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
        if accepted { isFocused = true }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isFocused = false }
        return resigned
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
