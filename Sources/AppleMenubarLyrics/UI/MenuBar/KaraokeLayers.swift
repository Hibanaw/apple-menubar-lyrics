import AppKit
import CoreText
import QuartzCore

// Shared by the menu bar and the panel: a line of lyrics laid out once, rendered to images
// once, and animated word by word by moving layer properties only — the window server
// composites it on the GPU, so a frame costs almost no CPU.

struct KaraokeTimedGlyph {
    let isSpace: Bool
    /// Han or kana: floats one character at a time.
    let isCJK: Bool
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
        isPlain: Bool,
        kerns: [CGFloat] = [],
        prefixKern: CGFloat = 0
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
        let nsText = displayText as NSString
        // Extra space after a word (or the prefix), to line words up with their readings.
        var spacing: [(range: NSRange, kern: CGFloat)] = []
        func addSpacing(after range: NSRange, _ kern: CGFloat) {
            guard kern != 0, range.length > 0, NSMaxRange(range) <= nsText.length else { return }
            spacing.append((nsText.rangeOfComposedCharacterSequence(at: NSMaxRange(range) - 1), kern))
        }
        addSpacing(after: NSRange(location: 0, length: (prefix as NSString).length), prefixKern)
        for (index, segment) in rebuilt.enumerated() where index < kerns.count {
            addSpacing(after: segment.range, kerns[index])
        }
        func attributed(_ attributes: [NSAttributedString.Key: Any], spaced: Bool) -> NSAttributedString {
            let string = NSMutableAttributedString(string: displayText, attributes: attributes)
            if spaced {
                for item in spacing {
                    string.addAttribute(.kern, value: item.kern, range: item.range)
                }
            }
            return string
        }
        // Positions include the spacing; widths of words and glyphs don't.
        let metrics = attributed([.font: font], spaced: true)
        let plainMetrics = attributed([.font: font], spaced: false)
        let segments = rebuilt.map { segment in
            let prefixRange = NSRange(location: 0, length: segment.range.location)
            let offset = metrics.attributedSubstring(from: prefixRange).size().width
            let width = plainMetrics.attributedSubstring(from: segment.range).size().width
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
                    plainMetrics: plainMetrics,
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
        let drawn = attributed(
            [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ],
            spaced: true
        )
        return KaraokeRow(
            text: displayText,
            font: font,
            width: metrics.size().width,
            layout: CTLineCreateWithAttributedString(drawn),
            segments: segments,
            prefixWidth: prefixWidth,
            isPlain: isPlain
        )
    }

    private static func timedGlyphs(
        in range: NSRange,
        text: String,
        metrics: NSAttributedString,
        plainMetrics: NSAttributedString,
        start: TimeInterval,
        end: TimeInterval,
        totalWidth: CGFloat
    ) -> [KaraokeTimedGlyph] {
        guard totalWidth > 0,
              let stringRange = Range(range, in: text) else { return [] }

        var ranges: [(range: NSRange, isSpace: Bool, isCJK: Bool)] = []
        text.enumerateSubstrings(
            in: stringRange,
            options: .byComposedCharacterSequences
        ) { substring, substringRange, _, _ in
            let scalars = substring?.unicodeScalars ?? "".unicodeScalars
            let isSpace = scalars.allSatisfy { $0.properties.isWhitespace }
            // As AMLL: ideographs and the range of kana and other CJK scripts.
            let isCJK = !isSpace && scalars.allSatisfy {
                $0.properties.isUnifiedIdeograph || (0x0800...0x9FFC).contains($0.value)
            }
            ranges.append((NSRange(substringRange, in: text), isSpace, isCJK))
        }

        let duration = max(0.01, end - start)
        var consumedWidth: CGFloat = 0
        return ranges.compactMap { glyphRange, isSpace, isCJK in
            let width = plainMetrics.attributedSubstring(from: glyphRange).size().width
            guard width > 0 else { return nil }
            let prefixRange = NSRange(location: 0, length: glyphRange.location)
            let offset = metrics.attributedSubstring(from: prefixRange).size().width
            let glyphStart = start + duration * TimeInterval(consumedWidth / totalWidth)
            consumedWidth += width
            let glyphEnd = start + duration * TimeInterval(consumedWidth / totalWidth)
            return KaraokeTimedGlyph(
                isSpace: isSpace,
                isCJK: isCJK,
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

/// A lyric row with its pronunciation under it, word by word, the way AMLL shows per-word
/// romanization: each word takes the width of the wider of the two, so every reading sits
/// under its word and lights up with it.
struct KaraokeAlignedRows {
    let main: KaraokeRow
    let reading: KaraokeRow

    /// Space after a reading, in its font size (AMLL's `padding-inline-end: 0.3em`).
    private static let readingGap: CGFloat = 0.3

    /// - Parameter readings: One per word; `nil` for words without a reading (spaces).
    static func make(
        words: [LyricWord],
        readings: [String?],
        prefix: String,
        font: NSFont,
        readingFont: NSFont
    ) -> KaraokeAlignedRows {
        let slots = slotWidths(words: words, readings: readings, font: font, readingFont: readingFont)
        var mainKerns: [CGFloat] = []
        var readingWords: [LyricWord] = []
        var readingKerns: [CGFloat] = []
        for (index, word) in words.enumerated() {
            mainKerns.append(slots[index] - width(word.text, font))
            // A space after each reading keeps them separate words.
            let text = (readings[index] ?? "") + " "
            readingWords.append(LyricWord(text: text, start: word.start, end: word.end))
            readingKerns.append(slots[index] - width(text, readingFont))
        }
        let readingPrefix = prefix.isEmpty ? "" : " "
        return KaraokeAlignedRows(
            main: KaraokeRow.make(
                words: words, fallbackText: "", prefix: prefix, font: font,
                limit: 10_000, isPlain: false, kerns: mainKerns
            ),
            reading: KaraokeRow.make(
                words: readingWords, fallbackText: "", prefix: readingPrefix, font: readingFont,
                limit: 10_000, isPlain: false, kerns: readingKerns,
                prefixKern: prefix.isEmpty ? 0 : width(prefix, font) - width(readingPrefix, readingFont)
            )
        )
    }

    /// Lays the words out on as many rows as `width` needs, breaking between words.
    static func wrapped(
        words: [LyricWord],
        readings: [String?],
        font: NSFont,
        readingFont: NSFont,
        width: CGFloat
    ) -> [KaraokeAlignedRows] {
        let slots = slotWidths(words: words, readings: readings, font: font, readingFont: readingFont)
        var result: [KaraokeAlignedRows] = []
        var start = 0
        var used: CGFloat = 0
        for index in words.indices {
            let isBlank = words[index].text.trimmingCharacters(in: .whitespaces).isEmpty
            if index > start, !isBlank, used + slots[index] > width {
                result.append(make(
                    words: Array(words[start..<index]), readings: Array(readings[start..<index]),
                    prefix: "", font: font, readingFont: readingFont
                ))
                start = index
                used = 0
            }
            used += slots[index]
        }
        if start < words.count {
            result.append(make(
                words: Array(words[start...]), readings: Array(readings[start...]),
                prefix: "", font: font, readingFont: readingFont
            ))
        }
        return result
    }

    private static func slotWidths(
        words: [LyricWord],
        readings: [String?],
        font: NSFont,
        readingFont: NSFont
    ) -> [CGFloat] {
        words.indices.map { index in
            let wordWidth = width(words[index].text, font)
            guard let reading = readings[index] else { return wordWidth }
            return max(wordWidth, width(reading, readingFont) + readingFont.pointSize * readingGap)
        }
    }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }
}

extension LyricLine {
    /// The pronunciation split to the line's words, one syllable per sung word (`nil` for
    /// spaces), when it matches them. Multi-character CJK words are first split into single
    /// characters sharing the word's time, as AMLL does, since readings go one per character.
    /// Otherwise `nil`: the pronunciation can only be shown as a whole.
    var wordReadings: (words: [LyricWord], readings: [String?])? {
        guard let transliteration, !words.isEmpty else { return nil }
        let tokens = transliteration.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return nil }
        for units in [words, Self.splittingCJK(words)] {
            let sung = units.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            guard tokens.count == sung.count else { continue }
            var next = tokens.makeIterator()
            let readings = units.map { word in
                word.text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : next.next()
            }
            return (units, readings)
        }
        return nil
    }

    /// The pronunciation as timed syllables, laid out on its own row (not aligned to the words).
    ///
    /// When each syllable matches a sung word (or character), it takes that one's timing.
    /// Otherwise the syllables share the line's sung span in proportion to their length.
    /// Lines without word timing get none.
    var pronunciationWords: [LyricWord] {
        guard let transliteration, !words.isEmpty else { return [] }
        let tokens = transliteration.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        func spaced(_ index: Int) -> String {
            index < tokens.count - 1 ? tokens[index] + " " : tokens[index]
        }

        if let aligned = wordReadings {
            let sung = aligned.words.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            return tokens.indices.map { LyricWord(text: spaced($0), start: sung[$0].start, end: sung[$0].end) }
        }

        let start = words.first?.start ?? time
        let end = max(start, words.last?.end ?? start)
        let totalLength = Double(tokens.reduce(0) { $0 + $1.count })
        var cursor = start
        return tokens.indices.map { index in
            let span = (end - start) * Double(tokens[index].count) / max(1, totalLength)
            defer { cursor += span }
            return LyricWord(text: spaced(index), start: cursor, end: cursor + span)
        }
    }

    private static func splittingCJK(_ words: [LyricWord]) -> [LyricWord] {
        words.flatMap { word -> [LyricWord] in
            let body = word.text.trimmingCharacters(in: .whitespaces)
            let characters = Array(body)
            let isCJK = characters.count > 1 && characters.allSatisfy { character in
                character.unicodeScalars.allSatisfy {
                    $0.properties.isUnifiedIdeograph || (0x0800...0x9FFC).contains($0.value)
                }
            }
            guard isCJK else { return [word] }
            let step = (word.end - word.start) / Double(characters.count)
            var pieces = characters.enumerated().map { index, character in
                LyricWord(
                    text: String(character),
                    start: word.start + step * Double(index),
                    end: word.start + step * Double(index + 1)
                )
            }
            if word.text.last?.isWhitespace == true {
                pieces.append(LyricWord(text: " ", start: word.end, end: word.end))
            }
            return pieces
        }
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

/// One piece of a row — a word, a syllable, a single CJK character, or a letter of a held
/// word — or a fixed piece such as the "⏸ " prefix: the dim text, the bright text over it
/// revealed by a soft-edged mask, and a transform for the float and the emphasis.
///
/// The motion follows Apple Music (as reverse-engineered by AMLL, applemusic-like-lyrics):
/// each piece rises as it is sung, easing out over at least a second; long held words are
/// split into letters that one after another swell, spread apart, glow and arc upward.
final class KaraokeWordLayers {
    /// Emphasis of one letter of a held word.
    struct Emphasis {
        /// When this letter starts (staggered after the previous letter).
        let start: TimeInterval
        /// Length of the swell; the float takes 1.4 times as long.
        let duration: TimeInterval
        /// Strength of the swell and spread.
        let amount: CGFloat
        /// Strength of the glow.
        let blur: CGFloat
        /// Letters left of the word's middle move left, letters right of it move right.
        let spread: CGFloat
    }

    enum Timing {
        /// `floated`: 0 at rest, 1 fully risen.
        case fixed(fraction: CGFloat, floated: CGFloat)
        case sung(
            start: TimeInterval,
            end: TimeInterval,
            feather: CGFloat,
            floatStart: TimeInterval,
            floatEnd: TimeInterval,
            emphasis: Emphasis?
        )
    }

    /// How far the glow may spread sideways past the piece.
    private static let glowMargin: CGFloat = 8

    let layer = CALayer()
    private let dim = CALayer()
    private let bright = CALayer()
    private let mask = CAGradientLayer()
    private let timing: Timing
    /// Rise of a sung piece (the font's float distance); 0 turns the float off.
    private let lift: CGFloat
    private let fontSize: CGFloat
    private let width: CGFloat
    private let glows: Bool
    /// Keep the dim text under sung words (the panel fades sung lines back to dim).
    private let keepsDim: Bool

    private var shownFraction: CGFloat = -1
    private var shownTransform = CATransform3DIdentity
    private var hasTransform = false
    private var shownGlow: CGFloat = -1

    /// - Parameter images: The whole row rendered once in each color; the piece shows its slice.
    init(
        row: KaraokeRow,
        images: RowImages,
        x: CGFloat,
        width: CGFloat,
        padding: CGFloat,
        colors: KaraokeColors,
        timing: Timing,
        lift: CGFloat,
        keepsDim: Bool = false
    ) {
        self.keepsDim = keepsDim
        fontSize = row.font.pointSize
        self.timing = timing
        self.lift = lift
        self.width = width
        self.glows = colors.glows
        let height = row.height + padding * 2
        // Centered on the float: at rest half the lift low, fully risen half the lift high.
        layer.frame = CGRect(x: x, y: -padding + lift / 2, width: width, height: height)

        let slice = CGRect(x: x / images.width, y: 0, width: width / images.width, height: 1)
        for (sublayer, image) in [(dim, images.dim), (bright, images.bright)] {
            sublayer.frame = layer.bounds
            sublayer.contentsScale = images.scale
            sublayer.contents = image
            sublayer.contentsRect = slice
            layer.addSublayer(sublayer)
        }
        bright.shadowColor = colors.active
        bright.shadowOffset = .zero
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
        var rise: CGFloat
        var swell: CGFloat = 0
        var feather: CGFloat = 0
        var emphasis: Emphasis?
        switch timing {
        case .fixed(let fixedFraction, let floated):
            fraction = fixedFraction
            rise = lift * floated
        case .sung(let start, let end, let edge, let floatStart, let floatEnd, let held):
            feather = edge
            fraction = CGFloat(min(1, max(0, (position - start) / max(0.01, end - start))))
            if let held {
                emphasis = held
                // Swells up and back down over its time.
                let x = Self.progress(position, from: held.start, duration: held.duration)
                swell = glowEnabled ? Easing.emphasis(x) : 0
                // Arcs up past its rest height, then settles risen.
                let t = Self.progress(position, from: held.start, duration: held.duration * 1.4)
                rise = lift * (sin(.pi * t) + t)
            } else {
                // Rises over its sung time, at least a second, easing out.
                let t = Self.progress(position, from: floatStart, duration: max(1, floatEnd - floatStart))
                rise = lift * Easing.easeOut(t)
            }
        }

        var transform = CATransform3DIdentity
        if let emphasis, swell > 0.0005 {
            let dx = -swell * 0.03 * emphasis.amount * emphasis.spread * fontSize
            let dy = swell * 0.025 * emphasis.amount * fontSize
            transform = CATransform3DMakeTranslation(dx, -rise - dy, 0)
            let scale = 1 + swell * 0.1 * emphasis.amount
            transform = CATransform3DScale(transform, scale, scale, 1)
        } else {
            transform = CATransform3DMakeTranslation(0, -rise, 0)
        }
        if !hasTransform || !CATransform3DEqualToTransform(transform, shownTransform) {
            layer.transform = transform
            shownTransform = transform
            hasTransform = true
        }

        let glow = glows ? swell * (emphasis?.blur ?? 0) : 0
        if abs(glow - shownGlow) > 0.001 {
            bright.shadowOpacity = Float(min(1, glow))
            bright.shadowRadius = min(0.3, (emphasis?.blur ?? 0) * 0.3) * fontSize
            shownGlow = glow
        }

        guard abs(fraction - shownFraction) > 0.0005 else { return }
        shownFraction = fraction
        dim.isHidden = fraction >= 1 && !keepsDim
        bright.isHidden = fraction <= 0
        if fraction > 0, fraction < 1 {
            if bright.mask == nil {
                bright.mask = mask
            }
            // The edge fades over part of the piece; it enters from the left and leaves at the right.
            let edge = (width + feather) * fraction
            let maskWidth = width + Self.glowMargin * 2
            mask.startPoint = CGPoint(x: (edge - feather + Self.glowMargin) / maskWidth, y: 0.5)
            mask.endPoint = CGPoint(x: (edge + Self.glowMargin) / maskWidth, y: 0.5)
        } else if bright.mask != nil {
            bright.mask = nil
        }
    }

    private static func progress(_ position: TimeInterval, from start: TimeInterval, duration: TimeInterval) -> CGFloat {
        CGFloat(min(1, max(0, (position - start) / max(0.01, duration))))
    }
}

/// A row rendered in the dim and the bright color.
struct RowImages {
    let dim: CGImage?
    let bright: CGImage?
    /// Width of the images in points.
    let width: CGFloat
    let scale: CGFloat
}

/// The easing curves of the float and the emphasis (CSS cubic Béziers).
enum Easing {
    private static let out = UnitBezier(0, 0, 0.58, 1)
    private static let swellIn = UnitBezier(0.2, 0.4, 0.58, 1)
    private static let swellOut = UnitBezier(0.3, 0, 0.58, 1)

    /// CSS `ease-out`.
    static func easeOut(_ x: CGFloat) -> CGFloat {
        out.value(at: x)
    }

    /// 0 → 1 over the first half, back to 0 over the second.
    static func emphasis(_ x: CGFloat) -> CGFloat {
        x < 0.5 ? swellIn.value(at: x * 2) : 1 - swellOut.value(at: x * 2 - 1)
    }

    /// A cubic Bézier from (0, 0) to (1, 1), solved for y at a given x.
    private struct UnitBezier {
        let cx, bx, ax, cy, by, ay: CGFloat

        init(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            cx = 3 * x1
            bx = 3 * (x2 - x1) - cx
            ax = 1 - cx - bx
            cy = 3 * y1
            by = 3 * (y2 - y1) - cy
            ay = 1 - cy - by
        }

        func value(at x: CGFloat) -> CGFloat {
            guard x > 0 else { return 0 }
            guard x < 1 else { return 1 }
            // Newton's method, falling back to bisection.
            var t = x
            for _ in 0..<8 {
                let error = ((ax * t + bx) * t + cx) * t - x
                if abs(error) < 1e-5 { return ((ay * t + by) * t + cy) * t }
                let slope = (3 * ax * t + 2 * bx) * t + cx
                if abs(slope) < 1e-6 { break }
                t -= error / slope
            }
            var low: CGFloat = 0
            var high: CGFloat = 1
            t = x
            for _ in 0..<30 {
                let value = ((ax * t + bx) * t + cx) * t
                if abs(value - x) < 1e-5 { break }
                if value < x { low = t } else { high = t }
                t = (low + high) / 2
            }
            return ((ay * t + by) * t + cy) * t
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

    /// Builds the layers of a row: one piece per sung unit, sweeping and floating as it is sung.
    /// - Parameters:
    ///   - sweeps: Whether the row lights up word by word; otherwise it is one static piece.
    ///   - endsLine: The row holds the end of the line, whose last held word is emphasized more.
    static func make(
        row: KaraokeRow,
        top: CGFloat,
        colors: KaraokeColors,
        scale: CGFloat,
        sweeps sweepsEnabled: Bool,
        float: Bool,
        staticPiece: StaticPiece,
        keepsDim: Bool = false,
        endsLine: Bool = true
    ) -> KaraokeRowLayers {
        let hasGlyphTiming = row.segments.contains { !$0.glyphs.isEmpty }
        let sweeps = sweepsEnabled && hasGlyphTiming
        // Apple Music floats words by 0.05 em at its large size; at menu bar and panel sizes
        // that is under a point, so this keeps the motion visible.
        let lift = sweeps && float ? max(1, row.font.pointSize * 0.08) : 0
        // Room above and below the text for the float and the swell.
        let padding = ceil(lift * 1.6 + row.font.pointSize * 0.05) + 3
        let rowLayers = KaraokeRowLayers(top: top, width: row.width, height: row.height)

        // Each color is rendered once for the whole row; the pieces share it.
        var rendered: [CGColor: CGImage] = [:]
        func images(_ dim: CGColor, _ bright: CGColor) -> RowImages {
            func image(_ color: CGColor) -> CGImage? {
                if let cached = rendered[color] { return cached }
                let image = KaraokeWordLayers.image(
                    of: row, x: 0, width: row.width, padding: padding, color: color, scale: scale
                )
                rendered[color] = image
                return image
            }
            let dimImage = image(dim)
            // The bitmap is rounded up to whole pixels: slice it by its own width.
            let width = dimImage.map { CGFloat($0.width) / scale } ?? row.width
            return RowImages(dim: dimImage, bright: image(bright), width: width, scale: scale)
        }

        func add(_ word: KaraokeWordLayers) {
            rowLayers.layer.addSublayer(word.layer)
            rowLayers.words.append(word)
        }

        guard sweeps else {
            add(KaraokeWordLayers(
                row: row, images: images(staticPiece.color, staticPiece.color), x: 0, width: row.width, padding: padding,
                colors: KaraokeColors(active: staticPiece.color, inactive: staticPiece.color, glows: false),
                timing: .fixed(fraction: staticPiece.fraction, floated: 0), lift: 0, keepsDim: keepsDim
            ))
            return rowLayers
        }

        if row.prefixWidth > 0 {
            add(KaraokeWordLayers(
                row: row, images: images(colors.inactive, colors.active), x: 0, width: row.prefixWidth, padding: padding,
                colors: colors, timing: .fixed(fraction: 1, floated: 1), lift: lift, keepsDim: keepsDim
            ))
        }

        let chunks = KaraokeChunk.split(row.segments)
        for (chunkIndex, chunk) in chunks.enumerated() {
            if let emphasis = chunk.emphasis(isLast: endsLine && chunkIndex == chunks.count - 1) {
                // A held word: letter by letter, each starting a little after the previous one.
                let letters = chunk.glyphs
                let count = CGFloat(letters.count)
                for (index, glyph) in letters.enumerated() {
                    let start = chunk.start + emphasis.duration / 2.5 / Double(letters.count) * Double(index)
                    add(KaraokeWordLayers(
                        row: row, images: images(colors.inactive, colors.active),
                        x: glyph.offset, width: glyph.width, padding: padding,
                        colors: colors,
                        timing: .sung(
                            start: glyph.start, end: glyph.end,
                            feather: min(glyph.width * 0.6, 8),
                            floatStart: start, floatEnd: start + emphasis.duration,
                            emphasis: .init(
                                start: start,
                                duration: emphasis.duration,
                                amount: emphasis.amount,
                                blur: emphasis.blur,
                                spread: count / 2 - CGFloat(index)
                            )
                        ),
                        lift: lift, keepsDim: keepsDim
                    ))
                }
                continue
            }
            // Otherwise each unit (a syllable, a word, or one CJK character) floats on its own.
            for unit in chunk.units {
                guard let first = unit.first, let last = unit.last else { continue }
                let width = last.offset + last.width - first.offset
                add(KaraokeWordLayers(
                    row: row, images: images(colors.inactive, colors.active),
                    x: first.offset, width: width, padding: padding,
                    colors: colors,
                    timing: .sung(
                        start: first.start, end: last.end,
                        feather: min(width / CGFloat(unit.count) * 0.6, 8),
                        floatStart: first.start, floatEnd: last.end,
                        emphasis: nil
                    ),
                    lift: lift, keepsDim: keepsDim
                ))
            }
        }
        return rowLayers
    }
}

/// Splits a row into the units that float on their own, the way AMLL does: CJK text one
/// character at a time; other text by its timed syllables, grouped into words (runs without
/// spaces), which decide whether the word is held long enough to be emphasized.
struct KaraokeChunk {
    /// Units in order; each is one or more glyphs that sweep and float together.
    var units: [[KaraokeTimedGlyph]] = []
    var isCJK = false

    var glyphs: [KaraokeTimedGlyph] { units.flatMap { $0 } }
    var start: TimeInterval { units.first?.first?.start ?? 0 }
    var end: TimeInterval { units.last?.last?.end ?? 0 }

    struct Emphasis {
        let duration: TimeInterval
        let amount: CGFloat
        let blur: CGFloat
    }

    /// AMLL's rule: held for a second or more; other than CJK, only words of 2 to 7 letters.
    func emphasis(isLast: Bool) -> Emphasis? {
        let length = end - start
        let letters = glyphs.count
        guard length >= 1, isCJK || (2...7).contains(letters) else { return nil }
        var duration = max(1, length)
        func curve(_ value: Double) -> Double { value > 1 ? value.squareRoot() : pow(value, 3) }
        var amount = curve(duration / 2) * 0.6
        var blur = curve(duration / 3) * 0.5
        // The line's last word is emphasized more.
        if isLast {
            amount *= 1.6
            blur *= 1.5
            duration *= 1.2
        }
        return Emphasis(duration: duration, amount: CGFloat(min(1.2, amount)), blur: CGFloat(min(0.8, blur)))
    }

    static func split(_ segments: [KaraokeSegment]) -> [KaraokeChunk] {
        var chunks: [KaraokeChunk] = []
        var current = KaraokeChunk()

        func flush() {
            if !current.units.isEmpty { chunks.append(current) }
            current = KaraokeChunk()
        }

        for segment in segments {
            var unit: [KaraokeTimedGlyph] = []
            func endUnit() {
                if !unit.isEmpty { current.units.append(unit) }
                unit = []
            }
            for glyph in segment.glyphs {
                if glyph.isSpace {
                    endUnit()
                    flush()
                } else if glyph.isCJK {
                    endUnit()
                    flush()
                    current.isCJK = true
                    current.units = [[glyph]]
                    flush()
                } else {
                    unit.append(glyph)
                }
            }
            // A syllable ends with its segment; the word goes on into the next segment
            // unless a space or CJK character comes between.
            endUnit()
        }
        flush()
        return chunks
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
