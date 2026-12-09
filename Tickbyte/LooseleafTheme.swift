//
//  LooseleafTheme.swift
//  Tickbyte
//
//  The design system's tokens — colour, type, metrics, paper — in one place, so no hex
//  literal or point size appears in view code. Values come from Looseleaf
//  (`src/styles/looseleaf.css`): a sheet of paper, drawn on in ink and pencil.
//
//  The panel is light only. It is paper, and paper does not invert; the panel window pins
//  the light appearance so every system-drawn detail (focus ring, cursor) agrees.
//

import AppKit

enum LooseleafTheme {

    // MARK: - Colour

    enum Palette {
        /// `--ll-slip`: the stock Looseleaf gives every popover.
        static let paper = NSColor(rgb: 0xFBF8F1)
        /// `--ll-ink`: prices and every pen line.
        static let ink = NSColor(rgb: 0x2A2420)
        /// `--ll-pencil`: stale figures and pencil marks.
        static let pencil = NSColor(rgb: 0x6B6660)
        /// `--ll-pencil-text`: small capitals, the lightest text that still passes AA.
        static let pencilText = NSColor(rgb: 0x5A554E)
        /// `--ll-pencil-mark`: the open reference line and the chart's graphite wash.
        static let pencilMark = NSColor(rgb: 0x8E887F)
        /// Up is red, down is green — the tape convention. `red` is also the lost stamp.
        static let red = NSColor(rgb: 0xC2412D)
        static let green = NSColor(rgb: 0x3B7A4B)
        /// `--ll-hi`: highlighter, the button's hover wash and active toggle fill.
        static let highlighter = NSColor(rgb: 0xF8DC4C)
        /// `--ll-marker`: warm orange wash on pressed buttons and toggles.
        static let marker = NSColor(rgb: 0xDF6B3C)
        /// `--ll-focus`: blue ink ring for keyboard focus.
        static let focus = NSColor(rgb: 0x2C4F9E)
        /// `--ll-photo`: the bright paper of the tape's crinkles.
        static let photo = NSColor(rgb: 0xFFFDF6)
        /// `--ll-kraft`: the brown in masking tape.
        static let kraft = NSColor(rgb: 0xDCC8A3)
        /// `--ll-tape` and `--ll-tape-edge`.
        static let tape = NSColor(srgbRed: 246 / 255, green: 244 / 255, blue: 236 / 255, alpha: 0.5)
        static let tapeEdge = NSColor(srgbRed: 140 / 255, green: 135 / 255, blue: 120 / 255, alpha: 0.35)
        /// `--ll-shade` (58 44 30): the warm brown every paper shadow is cast in.
        static func shade(alpha: CGFloat) -> NSColor {
            NSColor(srgbRed: 58 / 255, green: 44 / 255, blue: 30 / 255, alpha: alpha)
        }
    }

    // MARK: - Motion

    /// Looseleaf's motion timing (`--ll-dur-pop` = 0.18s), matching Apple's 1 Hz numeric
    /// ticker sweet spot so each tick leaves ~800ms of still reading time.
    enum Motion {
        static let numberRollDuration: TimeInterval = 0.18
    }

    /// The menu bar is a vibrant system surface over the user's wallpaper — not our
    /// canvas, and not paper. Its compositing tints any mid-grey toward the wallpaper's
    /// complement and any translucent ink loses font smoothing, so only the opaque extreme
    /// survives: code and value share one ink, and a stale item dims to one grey. Both
    /// follow the system appearance, unlike the panel.
    enum MenuBar {
        static let ink = dynamic(dark: 0xFFFFFF, light: 0x000000)
        static let stale = dynamic(dark: 0x666666, light: 0x999999)

        private static func dynamic(dark: Int, light: Int) -> NSColor {
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(rgb: isDark ? dark : light)
            }
        }
    }

    // MARK: - Type

    private enum Family {
        /// Looseleaf's one hand-drawn face. Its digits are tabular, so a ticking price
        /// never shifts sideways.
        static let hand = "Kevin Sans"
        /// The menu bar's face, unchanged from before the panel became paper.
        static let mono = "Space Mono"
    }

    /// Three sizes on the panel and one on the menu bar. A fourth is a spacing problem.
    enum TypeSize {
        static let hero: CGFloat = 27
        static let value: CGFloat = 14
        static let label: CGFloat = 10
        static let menuBar: CGFloat = 12
    }

    /// Small capitals (state tags, chart notes) need wide tracking to read as labels.
    static let labelTracking: CGFloat = 0.1

    private struct FontKey: Hashable {
        let family: String
        let size: CGFloat
        let weightRaw: CGFloat
    }

    private static let fontCacheLock = NSLock()
    private static var fontCache: [FontKey: NSFont] = [:]

    static func hand(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        cachedFont(family: Family.hand, size: size, weight: weight) {
            .systemFont(ofSize: size, weight: weight)
        }
    }

    static func mono(size: CGFloat) -> NSFont {
        cachedFont(family: Family.mono, size: size, weight: .regular) {
            .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    private static func cachedFont(
        family: String,
        size: CGFloat,
        weight: NSFont.Weight,
        fallback: () -> NSFont
    ) -> NSFont {
        let key = FontKey(family: family, size: size, weightRaw: weight.rawValue)
        fontCacheLock.lock()
        if let cached = fontCache[key] {
            fontCacheLock.unlock()
            return cached
        }
        fontCacheLock.unlock()

        let resolved = resolve(family, size: size, weight: weight) ?? fallback()
        fontCacheLock.lock()
        fontCache[key] = resolved
        fontCacheLock.unlock()
        return resolved
    }

    private static func resolve(_ family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        _ = registration
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [NSFontDescriptor.TraitKey.weight: weight],
        ])
        // A missing family still yields a descriptor, so confirm the match rather than
        // silently rendering the system fallback in place of the design's face.
        guard let font = NSFont(descriptor: descriptor, size: size), font.familyName == family else { return nil }
        return font
    }

    /// Registers the bundled faces into this process only — the app never installs
    /// fonts system-wide. Runs once, lazily, on the first font lookup. CoreText reads
    /// Looseleaf's WOFF2 files directly, so they are bundled as shipped.
    private static let registration: Void = {
        // Both lookups: Xcode flattens bundled resources, but a folder reference would
        // keep the Fonts directory — a missing face silently downgrades the whole panel
        // to system type, so it is worth checking both places.
        var urls: [URL] = []
        for ext in ["ttf", "woff2"] {
            urls += Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? []
            urls += Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: "Fonts") ?? []
        }
        for url in Set(urls) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    // MARK: - Paper

    /// Looseleaf's `fine` tooth for slip stock: fibre, slip grain and a large soft cloud,
    /// laid over the paper colour in that order. Each tile is drawn at its CSS size; the
    /// files are 2x except the cloud, which is meant to be soft.
    enum Texture {
        static let tiles: [NSImage] = [
            ("paper-fibre", 240),
            ("paper-slip", 128),
            ("paper-cloud", 720),
        ].compactMap { name, points in
            let url = Bundle.main.url(forResource: name, withExtension: "png")
                ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Paper")
            guard let url, let image = NSImage(contentsOf: url) else { return nil }
            image.size = NSSize(width: points, height: points)
            return image
        }

        static let patternColors: [NSColor] = tiles.map { NSColor(patternImage: $0) }
    }

    // MARK: - Metrics

    /// Spacing follows Looseleaf's Card rather than its Popover: the panel holds two
    /// charts, which is card content, and the popover's 16pt inset left it cramped.
    enum Metric {
        static let paperWidth: CGFloat = 320
        static let paddingTop: CGFloat = 30
        static let paddingSide: CGFloat = 24
        static let paddingBottom: CGFloat = 22
        static let coinGap: CGFloat = 32
        static let quoteGap: CGFloat = 6
        static let figuresGap: CGFloat = 6
        static let chartGap: CGFloat = 14
        static let separatorGapTop: CGFloat = 22
        static let separatorGapBottom: CGFloat = 16
        static let headHeight: CGFloat = 22
        /// About 4.5:1 for the plotted line once the pen's margins are taken off, so a
        /// day of 5-minute closes keeps its smaller swings.
        static let chartHeight: CGFloat = 72
        static let buttonHeight: CGFloat = 28
        static let buttonInset: CGFloat = 11
        static let toggleHeight: CGFloat = 28
        static let toggleSegmentInset: CGFloat = 9
        static let tagHeight: CGFloat = 18
        static let tagInset: CGFloat = 8
        /// The sheet hangs from the menu bar's bottom edge and the tape sits centred on
        /// that seam, half on the bar and half on the paper, so it reads as stuck to the
        /// bar. Its height is what keeps that safe: 6pt onto the bar stays under the bar's
        /// vertically centred text on both the 24pt and the 37pt (notched) bar. A taller
        /// strip, still centred, would cover the bottom of our own status title.
        static let tapeSize = CGSize(width: 70, height: 12)
        static let tapeOverhang: CGFloat = tapeSize.height / 2
        /// Room around the sheet for its shadow and the tape's overhang (plus its 2° tilt).
        /// The top is kept tight: the window covers this much of the menu bar. Sides and
        /// bottom leave enough margin for the 16pt blur to feather cleanly over white.
        static let shadowInsets = NSEdgeInsets(top: 8, left: 24, bottom: 34, right: 24)
        static let screenMargin: CGFloat = 8
    }
}

extension NSColor {
    convenience init(rgb: Int) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}
