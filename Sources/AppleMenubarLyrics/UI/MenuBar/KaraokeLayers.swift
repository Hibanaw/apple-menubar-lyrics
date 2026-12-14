import AppKit
import CoreText
import QuartzCore

// Shared by the menu bar and the panel: a line of lyrics laid out once, rendered to images
// once, and animated word by word by moving layer properties only — the window server
// composites it on the GPU, so a frame costs almost no CPU.

struct KaraokeTimedGlyph {
    let start: TimeInterval
    let end: TimeInterval
    let offset: CGFloat
    let width: CGFloat
}

struct KaraokeSegment {
    let range: NSRange
    let start: TimeInterval
    let end: TimeInterval
    let offset: CGFloat
    let width: CGFloat
    let glyphs: [KaraokeTimedGlyph]
}

/// One laid-out row of text: the lyric itself or its pronunciation.
struct KaraokeRow {
    let text: String
    let font: NSFont
    let width: CGFloat
    let layout: CTLine
    let segments: [KaraokeSegment]
    let prefixWidth: CGFloat
    /// Draw the whole row in the highlight color without a sweep (song title placeholder).
    let isPlain: Bool

    var height: CGFloat { ceil(font.ascender - font.descender) }
}

extension KaraokeRow {
    static func make(
        words: [LyricWord],
        fallbackText: String,
        prefix: String,
        font: NSFont,
        limit: Int,
        isPlain: Bool
    ) -> KaraokeRow {
        let result = NSMutableString(string: prefix)
        var rebuilt: [KaraokeSegment] = []
        var remaining = max(1, limit - prefix.count)
        var truncated = false

        for word in words {
            guard remaining > 0 else {
                truncated = true
                break
            }
            let characters = Array(word.text)
            let take = min(remaining, characters.count)
            let text = String(characters.prefix(take))
            let location = result.length
            result.append(text)
            let consumedFraction = characters.isEmpty ? 1 : Double(take) / Double(characters.count)
            rebuilt.append(
                KaraokeSegment(
                    range: NSRange(location: location, length: (text as NSString).length),
                    start: word.start,
                    end: word.start + (word.end - word.start) * consumedFraction,
                    offset: 0,
                    width: 0,
                    glyphs: []
                )
            )
            remaining -= take
            if take < characters.count {
                truncated = true
                break
            }
        }

        if words.isEmpty {
            let characters = Array(fallbackText)
            let take = min(remaining, characters.count)
            result.append(String(characters.prefix(take)))
            truncated = take < characters.count
        }
        if truncated, result.length > 0 {
            let lastRange = result.rangeOfComposedCharacterSequence(at: result.length - 1)
            result.replaceCharacters(in: lastRange, with: "…")
            rebuilt = rebuilt.compactMap { segment in
                guard NSMaxRange(segment.range) <= result.length else { return nil }
                return segment
            }
        }

        let displayText = result as String
        let metrics = NSAttributedString(
            string: displayText,
            attributes: [.font: font]
        )
        let segments = rebuilt.map { segment in
            let prefixRange = NSRange(location: 0, length: segment.range.location)
            let offset = metrics.attributedSubstring(from: prefixRange).size().width
            let width = metrics.attributedSubstring(from: segment.range).size().width
            return KaraokeSegment(
                range: segment.range,
                start: segment.start,
                end: segment.end,
                offset: offset,
                width: width,
                glyphs: timedGlyphs(
                    in: segment.range,
                    text: displayText,
                    metrics: metrics,
                    start: segment.start,
                    end: segment.end,
                    totalWidth: width
                )
            )
        }
        let prefixLength = (prefix as NSString).length
        let prefixWidth = prefixLength > 0
            ? metrics.attributedSubstring(
                from: NSRange(location: 0, length: prefixLength)
            ).size().width
            : 0
        // Foreground color comes from the context so each pass can pick its own color.
        let attributed = NSAttributedString(
            string: displayText,
            attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ]
        )
        return KaraokeRow(
            text: displayText,
            font: font,
            width: metrics.size().width,
            layout: CTLineCreateWithAttributedString(attributed),
            segments: segments,
            prefixWidth: prefixWidth,
            isPlain: isPlain
        )
    }

    private static func timedGlyphs(
        in range: NSRange,
        text: String,
        metrics: NSAttributedString,
        start: TimeInterval,
        end: TimeInterval,
        totalWidth: CGFloat
    ) -> [KaraokeTimedGlyph] {
        guard totalWidth > 0,
              let stringRange = Range(range, in: text) else { return [] }

        var ranges: [NSRange] = []
        text.enumerateSubstrings(
            in: stringRange,
            options: .byComposedCharacterSequences
        ) { _, substringRange, _, _ in
            ranges.append(NSRange(substringRange, in: text))
        }

        let duration = max(0.01, end - start)
        var consumedWidth: CGFloat = 0
        return ranges.compactMap { glyphRange in
            let width = metrics.attributedSubstring(from: glyphRange).size().width
            guard width > 0 else { return nil }
            let prefixRange = NSRange(location: 0, length: glyphRange.location)
            let offset = metrics.attributedSubstring(from: prefixRange).size().width
            let glyphStart = start + duration * TimeInterval(consumedWidth / totalWidth)
            consumedWidth += width
            let glyphEnd = start + duration * TimeInterval(consumedWidth / totalWidth)
            return KaraokeTimedGlyph(
                start: glyphStart,
                end: glyphEnd,
                offset: offset,
                width: width
            )
        }
    }

    /// Lays the words out on as many rows as `width` needs, breaking between words.
    static func wrapped(words: [LyricWord], fallbackText: String, font: NSFont, width: CGFloat) -> [KaraokeRow] {
        guard !words.isEmpty else {
            return [make(words: [], fallbackText: fallbackText, prefix: "", font: font, limit: 10_000, isPlain: false)]
        }
        func measure(_ words: ArraySlice<LyricWord>) -> CGFloat {
            let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            return NSAttributedString(string: text, attributes: [.font: font]).size().width
        }
        var rows: [KaraokeRow] = []
        var start = words.startIndex
        var end = start
        while end < words.endIndex {
            if end > start, measure(words[start...end]) > width {
                rows.append(make(words: Array(words[start..<end]), fallbackText: "", prefix: "", font: font, limit: 10_000, isPlain: false))
                start = end
            }
            end += 1
        }
        rows.append(make(words: Array(words[start..<end]), fallbackText: "", prefix: "", font: font, limit: 10_000, isPlain: false))
        return rows
    }
}

/// Colors a row is rendered in.
struct KaraokeColors: Equatable {
    let active: CGColor
    let inactive: CGColor
    /// Glow on held words: only on a dark background, where a light glow reads as light.
    let glows: Bool

    /// Resolves `active` and `inactive` against `appearance`.
    static func resolve(active: NSColor, inactive: NSColor, in appearance: NSAppearance) -> KaraokeColors {
        var colors = KaraokeColors(active: active.cgColor, inactive: inactive.cgColor, glows: false)
        appearance.performAsCurrentDrawingAppearance {
            colors = KaraokeColors(active: active.cgColor, inactive: inactive.cgColor, glows: isLight(active))
        }
        return colors
    }

    static func isLight(_ color: NSColor) -> Bool {
    guard let rgb = NSColor(cgColor: color.cgColor)?.usingColorSpace(.sRGB) else { return false }
    return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent > 0.6
}
}

/// One row of a line, moved sideways as a whole to scroll long lines.
final class KaraokeRowLayers {
    let layer = CALayer()
    var words: [KaraokeWordLayers] = []
    private var shownX: CGFloat = .nan

    init(top: CGFloat, width: CGFloat, height: CGFloat) {
        layer.frame = CGRect(x: 0, y: top, width: width, height: height)
    }

    func setOriginX(_ x: CGFloat, scale: CGFloat) {
        // Whole device pixels keep the text crisp.
        let snapped = (x * scale).rounded() / scale
        guard snapped != shownX else { return }
        shownX = snapped
        layer.frame.origin.x = snapped
    }
}

/// One word (or a fixed piece such as the "⏸ " prefix): the dim text, the bright text over
/// it revealed by a soft-edged mask, and a transform for the lift and swell.
final class KaraokeWordLayers {
    enum Timing {
        case fixed(fraction: CGFloat, floated: CGFloat)
        case sung(start: TimeInterval, end: TimeInterval, feather: CGFloat, canEmphasize: Bool)
    }

    /// How far the glow may spread sideways past the word.
    private static let glowMargin: CGFloat = 8

    let layer = CALayer()
    private let dim = CALayer()
    private let bright = CALayer()
    private let mask = CAGradientLayer()
    private let timing: Timing
    private let lift: CGFloat
    private let width: CGFloat
    private let glows: Bool
    /// Keep the dim text under sung words (the panel fades sung lines back to dim).
    private let keepsDim: Bool
    private let glowRadius: CGFloat

    private var shownFraction: CGFloat = -1
    private var shownLift: CGFloat = .nan
    private var shownEmphasis: CGFloat = -1

    init(
        row: KaraokeRow,
        x: CGFloat,
        width: CGFloat,
        padding: CGFloat,
        scale: CGFloat,
        colors: KaraokeColors,
        timing: Timing,
        lift: CGFloat,
        keepsDim: Bool = false
    ) {
        self.keepsDim = keepsDim
        glowRadius = row.font.pointSize * 0.23
        self.timing = timing
        self.lift = lift
        self.width = width
        self.glows = colors.glows
        let height = row.height + padding * 2
        layer.frame = CGRect(x: x, y: -padding, width: width, height: height)

        for (sublayer, color) in [(dim, colors.inactive), (bright, colors.active)] {
            sublayer.frame = layer.bounds
            sublayer.contentsScale = scale
            sublayer.contents = KaraokeWordLayers.image(
                of: row, x: x, width: width, padding: padding, color: color, scale: scale
            )
            layer.addSublayer(sublayer)
        }
        bright.shadowColor = colors.active
        bright.shadowOffset = .zero
        bright.shadowRadius = glowRadius
        bright.shadowOpacity = 0

        mask.frame = CGRect(
            x: -Self.glowMargin, y: 0,
            width: width + Self.glowMargin * 2, height: height
        )
        mask.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
    }

    /// Opacity of the dim text.
    func setDimOpacity(_ opacity: Float) {
        if dim.opacity != opacity { dim.opacity = opacity }
    }

    /// Opacity of the lit text: the panel fades it out when a line stops being current.
    func setHighlight(_ opacity: Float) {
        if bright.opacity != opacity { bright.opacity = opacity }
    }

    func update(position: TimeInterval, glowEnabled: Bool) {
        var fraction: CGFloat
        var floated: CGFloat
        var emphasis: CGFloat = 0
        var feather: CGFloat = 0
        switch timing {
        case .fixed(let fixedFraction, let fixedFloated):
            fraction = fixedFraction
            floated = fixedFloated
        case .sung(let start, let end, let edge, let canEmphasize):
            feather = edge
            let duration = end - start
            fraction = CGFloat(min(1, max(0, (position - start) / max(0.01, duration))))
            // The whole word floats together, over its sung time (at least 0.4 s), easing out.
            let progress = min(1, max(0, (position - start) / max(0.4, duration)))
            floated = CGFloat(1 - pow(1 - progress, 3))
            // Long held words are emphasized while they are sung, peaking halfway.
            if glowEnabled, canEmphasize, position > start, position < end + 0.3 {
                let t = min(1, max(0, (position - start) / (duration + 0.3)))
                emphasis = CGFloat(sin(.pi * t)) * CGFloat(min(1, (duration - 0.8) / 1.2))
            }
        }

        let liftNow = lift * (0.5 - floated)
        if abs(liftNow - shownLift) > 0.005 || abs(emphasis - shownEmphasis) > 0.001 || shownLift.isNaN {
            var transform = CATransform3DMakeTranslation(0, liftNow, 0)
            if emphasis > 0.001 {
                let swell = 1 + 0.07 * emphasis
                transform = CATransform3DScale(transform, swell, swell, 1)
            }
            layer.transform = transform
            shownLift = liftNow
        }

        if abs(emphasis - shownEmphasis) > 0.001 {
            let glow = glows ? emphasis : 0
            bright.shadowOpacity = Float(0.85 * glow)
            bright.shadowRadius = glowRadius * max(glow, 0.01)
            shownEmphasis = emphasis
        }

        guard abs(fraction - shownFraction) > 0.0005 else { return }
        shownFraction = fraction
        dim.isHidden = fraction >= 1 && !keepsDim
        bright.isHidden = fraction <= 0
        if fraction > 0, fraction < 1 {
            if bright.mask == nil {
                bright.mask = mask
            }
            // The edge fades over part of the word; it enters from the left and leaves at the right.
            let edge = (width + feather) * fraction
            let maskWidth = width + Self.glowMargin * 2
            mask.startPoint = CGPoint(x: (edge - feather + Self.glowMargin) / maskWidth, y: 0.5)
            mask.endPoint = CGPoint(x: (edge + Self.glowMargin) / maskWidth, y: 0.5)
        } else if bright.mask != nil {
            bright.mask = nil
        }
    }
}

extension KaraokeRowLayers {
    /// What a row without its own sweep (song title, untimed line or reading) shows.
    struct StaticPiece {
        let color: CGColor
        /// 1: drawn as lit text, 0: as dim text.
        let fraction: CGFloat
    }

    /// Builds the layers of a row: one piece per timed word, sweeping and floating as it is sung.
    /// - Parameter sweeps: Whether the row lights up word by word; otherwise it is one static piece.
    static func make(
        row: KaraokeRow,
        top: CGFloat,
        colors: KaraokeColors,
        scale: CGFloat,
        sweeps sweepsEnabled: Bool,
        float: Bool,
        staticPiece: StaticPiece,
        keepsDim: Bool = false
    ) -> KaraokeRowLayers {
        let hasGlyphTiming = row.segments.contains { !$0.glyphs.isEmpty }
        let sweeps = sweepsEnabled && hasGlyphTiming
        // Like Apple Music, each word starts a little low and rises as it is sung. The row stays
        // centered: waiting words sit half the lift below the rest position, sung ones half above.
        let lift = sweeps && float ? max(0.8, row.font.pointSize * 0.1) : 0
        // Room above and below the text for the lift and the swell.
        let padding = ceil(lift) + 3
        let rowLayers = KaraokeRowLayers(top: top, width: row.width, height: row.height)

        func add(_ word: KaraokeWordLayers) {
            rowLayers.layer.addSublayer(word.layer)
            rowLayers.words.append(word)
        }

        guard sweeps else {
            add(KaraokeWordLayers(
                row: row, x: 0, width: row.width, padding: padding, scale: scale,
                colors: KaraokeColors(active: staticPiece.color, inactive: staticPiece.color, glows: false),
                timing: .fixed(fraction: staticPiece.fraction, floated: 0.5), lift: 0, keepsDim: keepsDim
            ))
            return rowLayers
        }

        if row.prefixWidth > 0 {
            add(KaraokeWordLayers(
                row: row, x: 0, width: row.prefixWidth, padding: padding, scale: scale,
                colors: colors, timing: .fixed(fraction: 1, floated: 1), lift: lift, keepsDim: keepsDim
            ))
        }
        for segment in row.segments where segment.width > 0 {
            let glyphCount = max(1, segment.glyphs.count)
            // About half a glyph, like the per-glyph edge of Apple Music.
            let feather = min(segment.width / CGFloat(glyphCount) * 0.6, 8)
            let duration = segment.end - segment.start
            add(KaraokeWordLayers(
                row: row, x: segment.offset, width: segment.width, padding: padding, scale: scale,
                colors: colors,
                timing: .sung(
                    start: segment.start,
                    end: segment.end,
                    feather: feather,
                    canEmphasize: duration >= 1 && segment.range.length <= 8
                ),
                lift: lift,
                keepsDim: keepsDim
            ))
        }
        return rowLayers
    }
}

extension KaraokeWordLayers {
    /// Renders the part of `row` between `x` and `x + width` (plus `padding` above and below)
    /// in one color, at the screen's scale.
    static func image(
        of row: KaraokeRow,
        x: CGFloat,
        width: CGFloat,
        padding: CGFloat,
        color: CGColor,
        scale: CGFloat
    ) -> CGImage? {
        let height = row.height + padding * 2
        let pixelWidth = Int(ceil(width * scale))
        let pixelHeight = Int(ceil(height * scale))
        guard pixelWidth > 0, pixelHeight > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(color)
        // Unflipped bitmap: the baseline sits the ascender (and padding) below the top.
        context.textPosition = CGPoint(x: -x, y: padding + row.height - row.font.ascender)
        CTLineDraw(row.layout, context)
        return context.makeImage()
    }
}

/// Calls back once per screen refresh, with the time the frame will be shown (on
/// `CACurrentMediaTime`'s clock), so motion advances evenly from frame to frame. Uses the
/// view's display link on macOS 14 and later; a 60 Hz timer before that.
final class FrameTicker: NSObject {
    private let handler: (CFTimeInterval) -> Void
    private var link: AnyObject?
    private var timer: Timer?

    init(view: NSView, handler: @escaping (CFTimeInterval) -> Void) {
        self.handler = handler
        super.init()
        if #available(macOS 14.0, *) {
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            // Smooth enough for text, and half the work of a 120 Hz screen.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.handler(CACurrentMediaTime())
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    @available(macOS 14.0, *)
    @objc private func tick(_ link: CADisplayLink) {
        handler(link.targetTimestamp)
    }

    /// Stops the callbacks; the ticker can't be restarted.
    func invalidate() {
        if #available(macOS 14.0, *) {
            (link as? CADisplayLink)?.invalidate()
        }
        link = nil
        timer?.invalidate()
        timer = nil
    }
}
