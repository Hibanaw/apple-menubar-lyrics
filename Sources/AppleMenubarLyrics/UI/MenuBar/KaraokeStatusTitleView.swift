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
        /// Layers of the outgoing line, which stay where they were when the change started.
        let layers: LineLayers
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
    /// Holds the layers of the lines; clips them to the item.
    private let contentLayer = CALayer()
    private var currentLayers: LineLayers?
    /// Colors the line's layers were made with.
    private var layerColors: RowColors?
    private var appearanceCheckPending = false

    private var activeColor = AppPreferences.menuBarLyricsActiveColor
    private var inactiveColor = AppPreferences.menuBarLyricsInactiveColor
    private var simulateWordTiming = AppPreferences.menuBarLyricsSimulateWordTiming
    private var transitionStyle = AppPreferences.menuBarLyricsTransition
    private var leadTime = AppPreferences.menuBarLyricsLeadTime
    private var showsPronunciation = AppPreferences.menuBarLyricsShowPronunciation
    private var wordFloat = AppPreferences.menuBarLyricsWordFloat
    private var wordGlow = AppPreferences.menuBarLyricsWordGlow

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installContentLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installContentLayer()
    }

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
            // Paused (no frames running), or a new line: show the state now.
            renderFrame()
        }
        return current?.text ?? ""
    }

    func deactivate() {
        stopTimer()
        lyrics = nil
        current = nil
        nextPrepared = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transition?.layers.container.removeFromSuperlayer()
        currentLayers?.container.removeFromSuperlayer()
        CATransaction.commit()
        transition = nil
        currentLayers = nil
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
        rebuildLayers()
    }

    // The menu bar switches between light and dark with the wallpaper, independent of the
    // app's appearance, so the colors are re-resolved. AppKit also swaps the appearance back and
    // forth while it snapshots the item for its replicas; checking once those settle keeps that
    // from rebuilding the layers (and cutting a line change short) for nothing.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !appearanceCheckPending else { return }
        appearanceCheckPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appearanceCheckPending = false
            if self.currentLayers != nil, self.resolvedColors() != self.layerColors {
                self.rebuildLayers()
            }
        }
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

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A change that is still running ends at once.
        transition?.layers.container.removeFromSuperlayer()
        transition = nil
        if current?.key.showsSameContent(as: newKey) != true {
            if let current, !current.text.isEmpty, let style = effectiveTransitionStyle,
               let outgoing = currentLayers {
                transition = Transition(layers: outgoing, startedAt: now, style: style)
                activateTimer()
            } else {
                currentLayers?.container.removeFromSuperlayer()
            }
            renderedOriginsX = [nil, nil]
            lastDrawTime = now
        } else {
            currentLayers?.container.removeFromSuperlayer()
        }
        current = prepared
        currentLayers = makeLayers(for: prepared)
        CATransaction.commit()
        // Refreshes the status item's replicas (its copy in the menu bar's overflow menu).
        needsDisplay = true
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

    // MARK: - Layers

    /// The lyrics are drawn as layers: each line's text is rendered to images once, and every
    /// frame only moves layer properties (sweep mask, lift, scale, glow, transition), which the
    /// window server composites on the GPU. Redrawing the view each frame instead costs several
    /// times more CPU, as AppKit also re-renders the whole status item for its replicas.
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // Nothing to draw: the content is in sublayers. A display request still refreshes the
        // replicas of the status item (the menu bar's overflow menu), from the layer tree.
    }

    override func layout() {
        super.layout()
        if contentLayer.frame != bounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentLayer.frame = bounds
            CATransaction.commit()
            if displayTimer == nil {
                renderFrame()
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuildLayers()
    }

    private func installContentLayer() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Lets the blur transition use a Core Image filter on the line's layer.
        layerUsesCoreImageFilters = true
        contentLayer.frame = bounds
        contentLayer.masksToBounds = true
        layer?.addSublayer(contentLayer)
    }

    /// Recreates the layers of the shown line, after its colors, scale or appearance changed.
    /// A line change in progress carries on with the outgoing line as it was.
    private func rebuildLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        currentLayers?.container.removeFromSuperlayer()
        currentLayers = current.map { makeLayers(for: $0) }
        CATransaction.commit()
        renderFrame()
        needsDisplay = true
    }

    /// Applies the state at the current (interpolated) position to the layers.
    private func renderFrame() {
        let now = CACurrentMediaTime()
        refreshLine(at: now)
        let position = interpolatedPosition(at: now)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var currentEffect = Effect.identity
        if let transition {
            let linear = min(1, max(0, (now - transition.startedAt) / Self.transitionDuration))
            let progress = CGFloat(linear * linear * (3 - 2 * linear))
            for row in transition.layers.rows {
                for word in row.words {
                    word.update(position: position, glowEnabled: wordGlow)
                }
            }
            apply(effect(transition.style, progress: progress, incoming: false), to: transition.layers)
            currentEffect = effect(transition.style, progress: progress, incoming: true)
            if linear >= 1 {
                transition.layers.container.removeFromSuperlayer()
                self.transition = nil
                currentEffect = .identity
                if !isPlaying {
                    stopTimer()
                }
            }
        }
        if let current, let layers = currentLayers {
            let originsX = smoothedOriginsX(for: current, position: position, at: now)
            for (index, row) in layers.rows.enumerated() {
                row.setOriginX(originsX[min(index, originsX.count - 1)], scale: backingScale)
                for word in row.words {
                    word.update(position: position, glowEnabled: wordGlow)
                }
            }
            apply(currentEffect, to: layers)
        }
        CATransaction.commit()
    }

    private func apply(_ effect: Effect, to layers: LineLayers) {
        let container = layers.container
        let opacity = Float(effect.alpha)
        if container.opacity != opacity {
            container.opacity = opacity
        }
        let origin = CGPoint(x: 0, y: effect.offsetY)
        if container.frame.origin != origin {
            container.frame = CGRect(origin: origin, size: bounds.size)
        }
        if effect.blurRadius > 0.05 {
            if container.filters == nil, let blur = CIFilter(name: "CIGaussianBlur") {
                blur.name = "blur"
                container.filters = [blur]
            }
            container.setValue(effect.blurRadius, forKeyPath: "filters.blur.inputRadius")
        } else if container.filters != nil {
            container.filters = nil
        }
    }

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    // MARK: - Building layers

    private func makeLayers(for line: PreparedLine) -> LineLayers {
        let layers = LineLayers()
        layers.container.frame = bounds
        let tops = rowTops(for: line)
        let scale = backingScale
        let colors = resolvedColors()
        layerColors = colors

        var rows = [(line.main, tops.main)]
        if let annotation = line.annotation, let top = tops.annotation {
            rows.append((annotation, top))
        }
        for (row, top) in rows {
            let rowLayers = makeRowLayers(row, top: top, colors: colors, scale: scale)
            layers.container.addSublayer(rowLayers.layer)
            layers.rows.append(rowLayers)
        }
        contentLayer.addSublayer(layers.container)
        return layers
    }

    private struct RowColors: Equatable {
        let active: CGColor
        let inactive: CGColor
        let glows: Bool
    }

    /// The colors resolved against the menu bar's appearance, not the app's.
    private func resolvedColors() -> RowColors {
        var colors = RowColors(active: activeColor.cgColor, inactive: inactiveColor.cgColor, glows: false)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = RowColors(
                active: activeColor.cgColor,
                inactive: inactiveColor.cgColor,
                // A glow only reads as light on a dark bar; on a light bar it would look like a smudge.
                glows: Self.isLight(activeColor)
            )
        }
        return colors
    }

    private func makeRowLayers(_ row: PreparedRow, top: CGFloat, colors: RowColors, scale: CGFloat) -> RowLayers {
        let shouldSweep = hasWordTiming || simulateWordTiming
        let hasGlyphTiming = row.segments.contains { !$0.glyphs.isEmpty }
        // Like Apple Music, each word starts a little low and rises as it is sung. The row stays
        // centered: waiting words sit half the lift below the rest position, sung ones half above.
        let sweeps = !row.isPlain && shouldSweep && hasGlyphTiming
        let lift = sweeps && wordFloat ? max(0.8, row.font.pointSize * 0.1) : 0
        // Room above and below the text for the lift and the swell.
        let padding = ceil(lift) + 3
        let rowLayers = RowLayers(top: top, width: row.width, height: row.height)

        func add(_ word: WordLayers) {
            rowLayers.layer.addSublayer(word.layer)
            rowLayers.words.append(word)
        }

        guard sweeps else {
            // Song title, or a line without timing: one static piece.
            let color = row.isPlain || !shouldSweep ? colors.active : colors.inactive
            add(WordLayers(
                row: row, x: 0, width: row.width, padding: padding, scale: scale,
                colors: RowColors(active: color, inactive: color, glows: false),
                timing: .fixed(fraction: 1, floated: 0.5), lift: 0
            ))
            return rowLayers
        }

        if row.prefixWidth > 0 {
            add(WordLayers(
                row: row, x: 0, width: row.prefixWidth, padding: padding, scale: scale,
                colors: colors, timing: .fixed(fraction: 1, floated: 1), lift: lift
            ))
        }
        for segment in row.segments where segment.width > 0 {
            let glyphCount = max(1, segment.glyphs.count)
            // About half a glyph, like the per-glyph edge of Apple Music.
            let feather = min(segment.width / CGFloat(glyphCount) * 0.6, 8)
            let duration = segment.end - segment.start
            add(WordLayers(
                row: row, x: segment.offset, width: segment.width, padding: padding, scale: scale,
                colors: colors,
                timing: .sung(
                    start: segment.start,
                    end: segment.end,
                    feather: feather,
                    canEmphasize: duration >= 1 && segment.range.length <= 8
                ),
                lift: lift
            ))
        }
        return rowLayers
    }

    private static func isLight(_ color: NSColor) -> Bool {
        guard let rgb = NSColor(cgColor: color.cgColor)?.usingColorSpace(.sRGB) else { return false }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent > 0.6
    }

    /// Renders the part of `row` between `x` and `x + width` (plus `padding` above and below)
    /// in one color, at the screen's scale.
    private static func image(
        of row: PreparedRow,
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


    // MARK: - Layer types

    /// The layers of one line: a container (for the line-change effect) holding its rows.
    private final class LineLayers {
        let container = CALayer()
        var rows: [RowLayers] = []
    }

    /// One row of a line, moved sideways as a whole to scroll long lines.
    private final class RowLayers {
        let layer = CALayer()
        var words: [WordLayers] = []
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
    private final class WordLayers {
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

        private var shownFraction: CGFloat = -1
        private var shownLift: CGFloat = .nan
        private var shownEmphasis: CGFloat = -1

        init(
            row: PreparedRow,
            x: CGFloat,
            width: CGFloat,
            padding: CGFloat,
            scale: CGFloat,
            colors: RowColors,
            timing: Timing,
            lift: CGFloat
        ) {
            self.timing = timing
            self.lift = lift
            self.width = width
            self.glows = colors.glows
            let height = row.height + padding * 2
            layer.frame = CGRect(x: x, y: -padding, width: width, height: height)

            for (sublayer, color) in [(dim, colors.inactive), (bright, colors.active)] {
                sublayer.frame = layer.bounds
                sublayer.contentsScale = scale
                sublayer.contents = KaraokeStatusTitleView.image(
                    of: row, x: x, width: width, padding: padding, color: color, scale: scale
                )
                layer.addSublayer(sublayer)
            }
            bright.shadowColor = colors.active
            bright.shadowOffset = .zero
            bright.shadowRadius = 3
            bright.shadowOpacity = 0

            mask.frame = CGRect(
                x: -Self.glowMargin, y: 0,
                width: width + Self.glowMargin * 2, height: height
            )
            mask.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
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
                bright.shadowRadius = 3 * max(glow, 0.01)
                shownEmphasis = emphasis
            }

            guard abs(fraction - shownFraction) > 0.0005 else { return }
            shownFraction = fraction
            dim.isHidden = fraction >= 1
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
            self?.renderFrame()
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
