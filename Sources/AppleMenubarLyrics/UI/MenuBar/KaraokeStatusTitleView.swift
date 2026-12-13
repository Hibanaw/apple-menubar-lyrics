import AppKit
import CoreImage
import CoreText
import QuartzCore

/// Draws the karaoke lyrics inside the status item.
///
/// Playback samples arrive about every 0.25 s; between them the view interpolates the position
/// and picks the current line itself on every frame, so a line change does not wait for the
/// next sample. With pronunciation enabled it draws two rows: the reading above the lyric.
final class KaraokeStatusTitleView: NSView {
    private struct TimedGlyph {
        let start: TimeInterval
        let end: TimeInterval
        let offset: CGFloat
        let width: CGFloat
    }

    private struct Segment {
        let range: NSRange
        let start: TimeInterval
        let end: TimeInterval
        let offset: CGFloat
        let width: CGFloat
        let glyphs: [TimedGlyph]
    }

    /// One laid-out row of text: the lyric itself or its pronunciation.
    private struct PreparedRow {
        let text: String
        let font: NSFont
        let width: CGFloat
        let layout: CTLine
        let segments: [Segment]
        let prefixWidth: CGFloat
        /// Draw the whole row in the highlight color without a sweep (song title placeholder).
        let isPlain: Bool

        var height: CGFloat { ceil(font.ascender - font.descender) }
    }

    /// What a prepared line was built from; a different key needs a new layout.
    private struct LineKey: Equatable {
        let line: LyricLine?
        let placeholder: String
        let paused: Bool
        let limit: Int
        let twoRows: Bool
        let height: CGFloat

        func showsSameContent(as other: LineKey) -> Bool {
            line == other.line && placeholder == other.placeholder
        }
    }

    private struct PreparedLine {
        let key: LineKey
        let main: PreparedRow
        let annotation: PreparedRow?

        var text: String { main.text }
    }

    private struct Transition {
        let outgoing: PreparedLine
        /// Horizontal origins of the outgoing rows, frozen when the change started.
        let originsX: [CGFloat]
        let startedAt: CFTimeInterval
        let style: MenuBarLineTransition
    }

    private struct Effect {
        var alpha: CGFloat = 1
        var blurRadius: CGFloat = 0
        var offsetY: CGFloat = 0

        static let identity = Effect()
    }

    private static let transitionDuration: CFTimeInterval = 0.35
    private static let maximumBlurRadius: CGFloat = 3.5
    private static let singleRowFont = NSFont.menuBarFont(ofSize: 13)
    /// How far the two rows may overlap vertically; readings rarely use the full ascender.
    private static let rowOverlap: CGFloat = 2

    private var lyrics: LyricsDocument?
    private var placeholder = ""
    private var limit = 120
    private var isPaused = false
    private var hasWordTiming = true
    private var current: PreparedLine?
    private var nextPrepared: PreparedLine?
    private var transition: Transition?
    private var renderedOriginsX: [CGFloat?] = [nil, nil]
    private var lastDrawTime: CFTimeInterval = 0

    private var basePosition: TimeInterval = 0
    private var sampledAt: CFTimeInterval = 0
    private var isPlaying = false
    private var displayTimer: Timer?

    private var activeColor = AppPreferences.menuBarLyricsActiveColor
    private var inactiveColor = AppPreferences.menuBarLyricsInactiveColor
    private var simulateWordTiming = AppPreferences.menuBarLyricsSimulateWordTiming
    private var transitionStyle = AppPreferences.menuBarLyricsTransition
    private var leadTime = AppPreferences.menuBarLyricsLeadTime
    private var showsPronunciation = AppPreferences.menuBarLyricsShowPronunciation
    private var wordFloat = AppPreferences.menuBarLyricsWordFloat
    private var wordGlow = AppPreferences.menuBarLyricsWordGlow

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    deinit {
        displayTimer?.invalidate()
    }

    // MARK: - Input

    /// Feeds a playback sample.
    /// - Parameter placeholder: Shown before the first lyric line (the song title).
    /// - Returns: The text currently shown, used as the button's accessibility title.
    func update(lyrics: LyricsDocument, track: TrackInfo, placeholder: String, limit: Int) -> String {
        let now = CACurrentMediaTime()
        let estimated = interpolatedPosition(at: now)
        let error = track.position - estimated
        if isPlaying, abs(error) < 0.75 {
            basePosition = estimated + error * 0.06
        } else {
            basePosition = track.position
        }
        sampledAt = now
        isPlaying = track.state == .playing
        isPaused = track.state == .paused
        if self.lyrics != lyrics {
            self.lyrics = lyrics
            nextPrepared = nil
        }
        hasWordTiming = lyrics.hasKaraoke
        self.placeholder = placeholder
        self.limit = limit

        let changed = refreshLine(at: now)
        if isPlaying || transition != nil {
            activateTimer()
        } else {
            stopTimer()
        }
        if changed || displayTimer == nil {
            needsDisplay = true
        }
        return current?.text ?? ""
    }

    func deactivate() {
        stopTimer()
        lyrics = nil
        current = nil
        nextPrepared = nil
        transition = nil
        renderedOriginsX = [nil, nil]
    }

    /// Re-reads the menu bar preferences and redraws.
    func reloadStyle() {
        activeColor = AppPreferences.menuBarLyricsActiveColor
        inactiveColor = AppPreferences.menuBarLyricsInactiveColor
        simulateWordTiming = AppPreferences.menuBarLyricsSimulateWordTiming
        transitionStyle = AppPreferences.menuBarLyricsTransition
        leadTime = AppPreferences.menuBarLyricsLeadTime
        showsPronunciation = AppPreferences.menuBarLyricsShowPronunciation
        wordFloat = AppPreferences.menuBarLyricsWordFloat
        wordGlow = AppPreferences.menuBarLyricsWordGlow
        nextPrepared = nil
        refreshLine(at: CACurrentMediaTime())
        needsDisplay = true
    }

    // The menu bar switches between light and dark with the wallpaper, independent of the
    // app's appearance. Redraw so the default colors re-resolve even while paused (no timer).
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Line selection

    private var usesTwoRows: Bool {
        guard showsPronunciation, let lyrics else { return false }
        return lyrics.lines.contains { !($0.transliteration ?? "").isEmpty }
    }

    private var effectiveTransitionStyle: MenuBarLineTransition? {
        switch transitionStyle {
        case .none:
            return nil
        case .blur, .slide:
            return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .fade : transitionStyle
        case .fade:
            return .fade
        }
    }

    private func key(for index: Int?) -> LineKey {
        var line: LyricLine?
        if let index, let lyrics, lyrics.lines.indices.contains(index) {
            line = lyrics.lines[index]
        }
        return LineKey(
            line: line,
            placeholder: line == nil ? placeholder : "",
            paused: isPaused,
            limit: limit,
            twoRows: line != nil && usesTwoRows,
            height: bounds.height
        )
    }

    /// Picks the line for the current (interpolated) position. Returns whether the layout changed.
    @discardableResult
    private func refreshLine(at now: CFTimeInterval) -> Bool {
        guard let lyrics else { return false }
        // Start the change a little before the line is sung, so it is readable in time.
        let lead = isPlaying ? leadTime : 0
        let index = lyrics.lineIndex(at: interpolatedPosition(at: now) + lead)
        let newKey = key(for: index)
        guard current?.key != newKey else { return false }

        let prepared: PreparedLine
        if let nextPrepared, nextPrepared.key == newKey {
            prepared = nextPrepared
        } else {
            prepared = prepare(newKey)
        }
        self.nextPrepared = nil

        if current?.key.showsSameContent(as: newKey) != true {
            if let current, !current.text.isEmpty, let style = effectiveTransitionStyle {
                let position = interpolatedPosition(at: now)
                transition = Transition(
                    outgoing: current,
                    originsX: [
                        renderedOriginsX[0] ?? targetOriginX(for: current.main, position: position),
                        renderedOriginsX[1] ?? current.annotation.map {
                            targetOriginX(for: $0, position: position)
                        } ?? 0
                    ],
                    startedAt: now,
                    style: style
                )
                activateTimer()
            } else {
                transition = nil
            }
            renderedOriginsX = [nil, nil]
            lastDrawTime = now
        }
        current = prepared
        prepareUpcomingLine(after: index)
        return true
    }

    /// Lays out the next line off the hot path so the change does not stall a frame.
    private func prepareUpcomingLine(after index: Int?) {
        guard isPlaying, let lyrics else {
            nextPrepared = nil
            return
        }
        let nextIndex = (index ?? -1) + 1
        guard lyrics.lines.indices.contains(nextIndex) else {
            nextPrepared = nil
            return
        }
        let nextKey = key(for: nextIndex)
        guard nextPrepared?.key != nextKey else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.nextPrepared?.key != nextKey, self.current?.key != nextKey else { return }
            self.nextPrepared = self.prepare(nextKey)
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let now = CACurrentMediaTime()
        refreshLine(at: now)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let position = interpolatedPosition(at: now)

        var currentEffect = Effect.identity
        if let transition {
            let linear = min(1, max(0, (now - transition.startedAt) / Self.transitionDuration))
            let progress = CGFloat(linear * linear * (3 - 2 * linear))
            render(
                transition.outgoing,
                originsX: transition.originsX,
                position: position,
                effect: effect(transition.style, progress: progress, incoming: false),
                in: context
            )
            currentEffect = effect(transition.style, progress: progress, incoming: true)
            if linear >= 1 {
                self.transition = nil
                if !isPlaying {
                    stopTimer()
                }
            }
        }

        guard let current, !current.text.isEmpty else { return }
        let originsX = smoothedOriginsX(for: current, position: position, at: now)
        render(current, originsX: originsX, position: position, effect: currentEffect, in: context)
    }

    private func effect(_ style: MenuBarLineTransition, progress: CGFloat, incoming: Bool) -> Effect {
        let visibility = incoming ? progress : 1 - progress
        switch style {
        case .none, .fade:
            return Effect(alpha: visibility)
        case .blur:
            return Effect(alpha: visibility, blurRadius: (1 - visibility) * Self.maximumBlurRadius)
        case .slide:
            let distance = bounds.height * 0.75
            return Effect(
                alpha: visibility,
                offsetY: incoming ? (1 - progress) * distance : -progress * distance
            )
        }
    }

    /// Top edge of each row.
    private func rowTops(for line: PreparedLine) -> (main: CGFloat, annotation: CGFloat?) {
        let height = bounds.height
        guard line.key.twoRows, let annotation = line.annotation else {
            return (floor((height - line.main.height) / 2), nil)
        }
        let total = annotation.height + line.main.height - Self.rowOverlap
        let top = floor((height - total) / 2)
        return (top + annotation.height - Self.rowOverlap, top)
    }

    private func render(
        _ line: PreparedLine,
        originsX: [CGFloat],
        position: TimeInterval,
        effect: Effect,
        in context: CGContext
    ) {
        guard effect.alpha > 0.001 else { return }
        let tops = rowTops(for: line)
        let body: (CGContext) -> Void = { target in
            self.drawRow(
                line.main,
                position: position,
                origin: CGPoint(x: originsX[0], y: tops.main + effect.offsetY),
                in: target
            )
            if let annotation = line.annotation, let top = tops.annotation {
                self.drawRow(
                    annotation,
                    position: position,
                    origin: CGPoint(x: originsX[1], y: top + effect.offsetY),
                    in: target
                )
            }
        }
        if effect.blurRadius > 0.05 {
            drawBlurred(body, radius: effect.blurRadius, alpha: effect.alpha, in: context)
        } else {
            context.saveGState()
            context.setAlpha(effect.alpha)
            body(context)
            context.restoreGState()
        }
    }

    /// Draws `body` into an offscreen bitmap, blurs it and composites it into `context`.
    /// Only used during a line change, on an image the size of the status item.
    private func drawBlurred(
        _ body: (CGContext) -> Void,
        radius: CGFloat,
        alpha: CGFloat,
        in context: CGContext
    ) {
        let scale = window?.backingScaleFactor ?? 2
        let pixelWidth = Int(ceil(bounds.width * scale))
        let pixelHeight = Int(ceil(bounds.height * scale))
        guard pixelWidth > 0, pixelHeight > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return }
        // Match the view's flipped, point-based coordinates.
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: 0, y: bounds.height)
        bitmap.scaleBy(x: 1, y: -1)
        body(bitmap)

        guard let image = bitmap.makeImage() else { return }
        let input = CIImage(cgImage: image)
        let blurred = input.applyingGaussianBlur(sigma: Double(radius * scale)).cropped(to: input.extent)
        guard let output = ciContext.createCGImage(blurred, from: input.extent) else { return }

        context.saveGState()
        context.setAlpha(alpha)
        // The view is flipped; flip back so the image is drawn upright.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(output, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()
    }

    /// A stretch of a row that sweeps and floats on its own timing: one glyph, or a timed
    /// segment without glyphs (such as a space).
    private struct SweepPiece {
        let rect: CGRect
        let fraction: CGFloat
        let lift: CGFloat
        /// 0…1 for a long held word while it is sung: it swells and, on a dark bar, glows.
        let emphasis: CGFloat
        /// Center of the word, for the swell.
        let anchor: CGPoint
    }

    private func drawRow(
        _ row: PreparedRow,
        position: TimeInterval,
        origin: CGPoint,
        in context: CGContext
    ) {
        // CoreText lays out in unflipped space; the view is flipped, so the baseline sits at the ascender.
        let baseline = CGPoint(x: origin.x, y: origin.y + row.font.ascender)
        let shouldSweep = hasWordTiming || simulateWordTiming
        guard !row.isPlain, shouldSweep else {
            draw(row.layout, color: activeColor, at: baseline, in: context)
            return
        }
        guard row.segments.contains(where: { !$0.glyphs.isEmpty }) else {
            draw(row.layout, color: inactiveColor, at: baseline, in: context)
            return
        }

        // Like Apple Music, each word starts a little low and rises as it is sung. The row stays
        // centered: waiting words sit half the lift below the rest position, sung ones half above.
        let lift = wordFloat ? max(0.8, row.font.pointSize * 0.1) : 0
        // Clip rects only limit the sweep horizontally; vertically they leave room for the lift and glow.
        let clipTop = origin.y - lift - 4
        let clipHeight = row.height + lift * 2 + 8

        func piece(offset: CGFloat, width: CGFloat, start: TimeInterval, end: TimeInterval,
                   segment: Segment?) -> SweepPiece {
            let fraction = CGFloat(min(1, max(0, (position - start) / max(0.01, end - start))))
            var floated: CGFloat = 1
            var emphasis: CGFloat = 0
            var anchor = CGPoint(x: origin.x + offset + width / 2, y: origin.y + row.height / 2)
            if let segment {
                anchor.x = origin.x + segment.offset + segment.width / 2
                // The whole word floats together, over its sung time (at least 0.4 s), easing out.
                let span = max(0.4, segment.end - segment.start)
                let progress = min(1, max(0, (position - segment.start) / span))
                floated = CGFloat(1 - pow(1 - progress, 3))
                // Long held words are emphasized while they are sung, peaking halfway.
                let duration = segment.end - segment.start
                if wordGlow, duration >= 1, segment.range.length <= 8, position > segment.start, position < segment.end + 0.3 {
                    let t = (position - segment.start) / (duration + 0.3)
                    emphasis = CGFloat(sin(.pi * min(1, max(0, t)))) * CGFloat(min(1, (duration - 0.8) / 1.2))
                }
            }
            return SweepPiece(
                rect: CGRect(x: origin.x + offset, y: clipTop, width: width, height: clipHeight),
                fraction: fraction,
                lift: lift * (0.5 - floated),
                emphasis: emphasis,
                anchor: anchor
            )
        }

        var pieces: [SweepPiece] = []
        if row.prefixWidth > 0 {
            pieces.append(SweepPiece(
                rect: CGRect(x: origin.x, y: clipTop, width: row.prefixWidth, height: clipHeight),
                fraction: 1, lift: -lift * 0.5, emphasis: 0, anchor: .zero
            ))
        }
        for segment in row.segments where segment.width > 0 {
            if segment.glyphs.isEmpty {
                pieces.append(piece(offset: segment.offset, width: segment.width,
                                    start: segment.start, end: segment.end, segment: segment))
            }
            for glyph in segment.glyphs {
                pieces.append(piece(offset: glyph.offset, width: glyph.width,
                                    start: glyph.start, end: glyph.end, segment: segment))
            }
        }

        // Batch the pieces at rest (not yet sung, or sung and settled) into one draw per color;
        // only the few in motion are drawn one by one.
        let waiting = CGMutablePath()
        let settled = CGMutablePath()
        var moving: [SweepPiece] = []
        for piece in pieces {
            if piece.fraction <= 0, piece.lift >= lift * 0.5, piece.emphasis == 0 {
                waiting.addRect(piece.rect)
            } else if piece.fraction >= 1, piece.lift <= -lift * 0.5, piece.emphasis == 0 {
                settled.addRect(piece.rect)
            } else {
                moving.append(piece)
            }
        }
        draw(row.layout, color: inactiveColor, at: baseline.offsetBy(dy: lift * 0.5), in: context, clippedTo: waiting)
        draw(row.layout, color: activeColor, at: baseline.offsetBy(dy: -lift * 0.5), in: context, clippedTo: settled)
        for piece in moving {
            drawMoving(piece, layout: row.layout, baseline: baseline.offsetBy(dy: piece.lift), in: context)
        }
    }

    /// Draws a piece mid-sweep: inactive underneath, then the highlight with a soft leading edge.
    private func drawMoving(_ piece: SweepPiece, layout: CTLine, baseline: CGPoint, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        if piece.emphasis > 0.001 {
            // Swell the word around its center; the clip rects scale with it.
            let scale = 1 + 0.07 * piece.emphasis
            context.translateBy(x: piece.anchor.x, y: piece.anchor.y)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -piece.anchor.x, y: -piece.anchor.y)
        }

        let rect = piece.rect
        if piece.fraction < 1 {
            draw(layout, color: inactiveColor, at: baseline, in: context, clippedTo: CGPath(rect: rect, transform: nil))
        }
        guard piece.fraction > 0 else { return }

        // A glow only reads as light on a dark bar; on a light bar it would look like a smudge.
        let glow = piece.emphasis > 0.01 && Self.isLight(activeColor) ? piece.emphasis : 0
        if glow > 0 {
            // The shadow of a transparency layer is clipped by the outer clip only, so the glow
            // can spill past the glyph box while the text itself stays inside it.
            context.clip(to: rect.insetBy(dx: -8, dy: 0))
            context.setShadow(offset: .zero, blur: 6 * glow, color: activeColor.withAlphaComponent(0.85 * glow).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        drawHighlight(piece, layout: layout, baseline: baseline, in: context)
        if glow > 0 {
            context.endTransparencyLayer()
        }
    }

    private func drawHighlight(_ piece: SweepPiece, layout: CTLine, baseline: CGPoint, in context: CGContext) {
        let rect = piece.rect
        guard piece.fraction < 1 else {
            draw(layout, color: activeColor, at: baseline, in: context, clippedTo: CGPath(rect: rect, transform: nil))
            return
        }
        // The edge fades over part of the glyph; it enters from the left and leaves at the right.
        let feather = min(rect.width * 0.6, 8)
        let edge = rect.minX + (rect.width + feather) * piece.fraction
        let solid = CGRect(x: rect.minX, y: rect.minY, width: max(0, edge - feather - rect.minX), height: rect.height)
        if solid.width > 0 {
            draw(layout, color: activeColor, at: baseline, in: context, clippedTo: CGPath(rect: solid, transform: nil))
        }
        context.saveGState()
        context.clip(to: rect)
        context.clip(to: CGRect(x: edge - feather, y: rect.minY, width: feather, height: rect.height), mask: Self.featherMask)
        draw(layout, color: activeColor, at: baseline, in: context)
        context.restoreGState()
    }

    private static func isLight(_ color: NSColor) -> Bool {
        // Resolved against the appearance being drawn (the menu bar's), not the app's.
        guard let rgb = NSColor(cgColor: color.cgColor)?.usingColorSpace(.sRGB) else { return false }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent > 0.6
    }

    /// Horizontal ramp from opaque (left) to clear (right), stretched over a sweep's soft edge.
    private static let featherMask: CGImage = {
        let width = 64
        let pixels = (0..<width).map { UInt8(255 - $0 * 255 / (width - 1)) }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )!
    }()

    private func draw(
        _ line: CTLine,
        color: NSColor,
        at baseline: CGPoint,
        in context: CGContext,
        clippedTo path: CGPath? = nil
    ) {
        if path?.isEmpty == true { return }
        context.saveGState()
        if let path {
            context.addPath(path)
            context.clip()
        }
        context.setFillColor(color.cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = baseline
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // MARK: - Horizontal scrolling

    private func targetOriginX(for row: PreparedRow, position: TimeInterval) -> CGFloat {
        horizontalOrigin(
            textWidth: row.width,
            position: position,
            segments: row.segments,
            prefixWidth: row.prefixWidth
        )
    }

    private func horizontalOrigin(
        textWidth: CGFloat,
        position: TimeInterval,
        segments: [Segment],
        prefixWidth: CGFloat
    ) -> CGFloat {
        let padding: CGFloat = 7
        guard textWidth > bounds.width - padding * 2 else {
            return floor((bounds.width - textWidth) / 2)
        }

        var cursor = prefixWidth
        for segment in segments {
            if position < segment.start {
                cursor = segment.offset
                break
            }
            if position < segment.end {
                let fraction = (position - segment.start) / max(0.01, segment.end - segment.start)
                cursor = segment.offset + segment.width * fraction
                break
            }
            cursor = segment.offset + segment.width
        }

        let desired = bounds.width * 0.56 - cursor
        let minimum = bounds.width - padding - textWidth
        return floor(min(padding, max(minimum, desired)))
    }

    /// Eases each row toward its scroll target so long lines glide instead of jumping.
    private func smoothedOriginsX(
        for line: PreparedLine,
        position: TimeInterval,
        at now: CFTimeInterval
    ) -> [CGFloat] {
        let elapsed = min(0.05, max(1.0 / 240.0, now - lastDrawTime))
        let blend = 1 - exp(-elapsed / 0.09)
        lastDrawTime = now
        return [line.main, line.annotation].enumerated().map { index, row in
            guard let row else { return 0 }
            let target = targetOriginX(for: row, position: position)
            let next = renderedOriginsX[index].map { $0 + (target - $0) * blend } ?? target
            renderedOriginsX[index] = next
            return next
        }
    }

    // MARK: - Layout

    private func prepare(_ key: LineKey) -> PreparedLine {
        let prefix = key.paused ? "⏸ " : ""
        guard let line = key.line else {
            let main = prepareRow(
                words: [],
                fallbackText: key.placeholder,
                prefix: prefix,
                font: Self.singleRowFont,
                limit: key.limit,
                isPlain: true
            )
            return PreparedLine(key: key, main: main, annotation: nil)
        }

        let fonts = key.twoRows
            ? Self.twoRowFonts(height: key.height)
            : (main: Self.singleRowFont, annotation: nil)
        let main = prepareRow(
            words: line.words,
            fallbackText: line.text,
            prefix: prefix,
            font: fonts.main,
            limit: key.limit,
            isPlain: false
        )
        var annotation: PreparedRow?
        if let annotationFont = fonts.annotation,
           let reading = line.transliteration?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reading.isEmpty {
            annotation = prepareRow(
                words: Self.pronunciationWords(for: line),
                fallbackText: reading,
                prefix: "",
                font: annotationFont,
                limit: key.limit * 4,
                isPlain: false
            )
        }
        return PreparedLine(key: key, main: main, annotation: annotation)
    }

    /// The largest lyric font, with a reading font about 70 % of it, whose rows fit `height`.
    private static func twoRowFonts(height: CGFloat) -> (main: NSFont, annotation: NSFont?) {
        func rowHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender) }
        var size: CGFloat = 12
        while size >= 9 {
            let main = NSFont.menuBarFont(ofSize: size)
            let annotation = NSFont.systemFont(ofSize: max(7, (size * 0.72 * 2).rounded() / 2), weight: .medium)
            if rowHeight(main) + rowHeight(annotation) - rowOverlap <= height {
                return (main, annotation)
            }
            size -= 0.5
        }
        return (NSFont.menuBarFont(ofSize: 9), NSFont.systemFont(ofSize: 7, weight: .medium))
    }

    /// Splits a line's pronunciation into timed syllables.
    ///
    /// When the reading has one token per timed unit (typical for Chinese: one syllable per
    /// character), each token takes that unit's timing. Otherwise the tokens share the line's
    /// sung span in proportion to their length. Lines without word timing get no timing.
    static func pronunciationWords(for line: LyricLine) -> [LyricWord] {
        guard let reading = line.transliteration,
              !line.words.isEmpty else { return [] }
        let tokens = reading.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        func spaced(_ index: Int) -> String {
            index < tokens.count - 1 ? tokens[index] + " " : tokens[index]
        }

        let timed = line.words.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if timed.count == tokens.count {
            return tokens.indices.map { LyricWord(text: spaced($0), start: timed[$0].start, end: timed[$0].end) }
        }

        let start = line.words.first?.start ?? line.time
        let end = max(start, line.words.last?.end ?? start)
        let totalLength = Double(tokens.reduce(0) { $0 + $1.count })
        var cursor = start
        return tokens.indices.map { index in
            let span = (end - start) * Double(tokens[index].count) / max(1, totalLength)
            defer { cursor += span }
            return LyricWord(text: spaced(index), start: cursor, end: cursor + span)
        }
    }

    private func prepareRow(
        words: [LyricWord],
        fallbackText: String,
        prefix: String,
        font: NSFont,
        limit: Int,
        isPlain: Bool
    ) -> PreparedRow {
        let result = NSMutableString(string: prefix)
        var rebuilt: [Segment] = []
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
                Segment(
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
            return Segment(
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
        return PreparedRow(
            text: displayText,
            font: font,
            width: metrics.size().width,
            layout: CTLineCreateWithAttributedString(attributed),
            segments: segments,
            prefixWidth: prefixWidth,
            isPlain: isPlain
        )
    }

    private func timedGlyphs(
        in range: NSRange,
        text: String,
        metrics: NSAttributedString,
        start: TimeInterval,
        end: TimeInterval,
        totalWidth: CGFloat
    ) -> [TimedGlyph] {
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
            return TimedGlyph(
                start: glyphStart,
                end: glyphEnd,
                offset: offset,
                width: width
            )
        }
    }

    // MARK: - Timing

    private func activateTimer() {
        guard displayTimer == nil, isPlaying || transition != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.needsDisplay = true
        }
        displayTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopTimer() {
        displayTimer?.invalidate()
        displayTimer = nil
    }

    private func interpolatedPosition(at now: CFTimeInterval) -> TimeInterval {
        basePosition + (isPlaying ? max(0, now - sampledAt) : 0)
    }
}

private extension CGPoint {
    func offsetBy(dy: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y + dy)
    }
}
