import AppKit
import CoreImage
import CoreText
import QuartzCore

/// Draws the karaoke lyrics inside the status item.
///
/// Playback samples arrive about every 0.25 s; between them the view interpolates the position
/// and picks the current line itself on every frame, so a line change does not wait for the
/// next sample. With pronunciation enabled it draws two rows: the lyric and its reading.
final class KaraokeStatusTitleView: NSView {
    private typealias PreparedRow = KaraokeRow
    private typealias Segment = KaraokeSegment
    private typealias RowColors = KaraokeColors
    private typealias RowLayers = KaraokeRowLayers

    /// What a prepared line was built from; a different key needs a new layout.
    private struct LineKey: Equatable {
        let line: LyricLine?
        let placeholder: String
        let paused: Bool
        let limit: Int
        let twoRows: Bool
        let height: CGFloat
        let readingBelow: Bool
        let alignsReading: Bool

        func showsSameContent(as other: LineKey) -> Bool {
            line == other.line && placeholder == other.placeholder
        }
    }

    private struct PreparedLine {
        let key: LineKey
        let main: PreparedRow
        let annotation: PreparedRow?
        /// The reading is laid out word by word under the lyric, so it scrolls with it.
        var annotationAligned = false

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
    private var displayTimer: FrameTicker?
    private var lastFrameTime: CFTimeInterval = 0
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
    private var pronunciationPosition = AppPreferences.menuBarLyricsPronunciationPosition
    private var alignsPronunciation = AppPreferences.menuBarLyricsAlignPronunciation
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
        pronunciationPosition = AppPreferences.menuBarLyricsPronunciationPosition
        alignsPronunciation = AppPreferences.menuBarLyricsAlignPronunciation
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
            height: bounds.height,
            readingBelow: pronunciationPosition == .below,
            alignsReading: alignsPronunciation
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
    /// - Parameter time: When the frame will be shown; by default now, but never before the
    ///   last frame (frames are rendered ahead of time, and going back would step the sweep back).
    private func renderFrame(at time: CFTimeInterval? = nil) {
        let now = max(time ?? CACurrentMediaTime(), lastFrameTime)
        lastFrameTime = now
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

    /// The colors resolved against the menu bar's appearance, not the app's.
    private func resolvedColors() -> RowColors {
        KaraokeColors.resolve(active: activeColor, inactive: inactiveColor, in: effectiveAppearance)
    }

    private func makeRowLayers(_ row: PreparedRow, top: CGFloat, colors: RowColors, scale: CGFloat) -> RowLayers {
        let shouldSweep = hasWordTiming || simulateWordTiming
        // Song title, or a line without timing: one static piece.
        let staticColor = row.isPlain || !shouldSweep ? colors.active : colors.inactive
        return KaraokeRowLayers.make(
            row: row,
            top: top,
            colors: colors,
            scale: scale,
            sweeps: !row.isPlain && shouldSweep,
            float: wordFloat,
            staticPiece: .init(color: staticColor, fraction: 1)
        )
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
        if line.key.readingBelow {
            return (top, top + line.main.height - Self.rowOverlap)
        }
        return (top + annotation.height - Self.rowOverlap, top)
    }


    // MARK: - Layer types

    /// The layers of one line: a container (for the line-change effect) holding its rows.
    private final class LineLayers {
        let container = CALayer()
        var rows: [RowLayers] = []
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
            // An aligned reading moves with its words.
            if index == 1, line.annotationAligned, let mainX = renderedOriginsX[0] {
                renderedOriginsX[1] = mainX
                return mainX
            }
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
            let main = KaraokeRow.make(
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
        if let annotationFont = fonts.annotation, key.alignsReading, let aligned = line.wordReadings {
            // Like AMLL: each syllable under its word, lighting up with it.
            let kept = Self.wordsWithin(limit: key.limit - prefix.count, of: aligned.words, readings: aligned.readings)
            let rows = KaraokeAlignedRows.make(
                words: kept.words, readings: kept.readings, prefix: prefix,
                font: fonts.main, readingFont: annotationFont
            )
            return PreparedLine(key: key, main: rows.main, annotation: rows.reading, annotationAligned: true)
        }
        let main = KaraokeRow.make(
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
            // Laid out on its own, centered and scrolled by itself.
            annotation = KaraokeRow.make(
                words: line.pronunciationWords,
                fallbackText: reading,
                prefix: "",
                font: annotationFont,
                limit: key.limit * 4,
                isPlain: false
            )
        }
        return PreparedLine(key: key, main: main, annotation: annotation)
    }

    /// The words that fit in `limit` characters; a cut line ends with "…".
    private static func wordsWithin(
        limit: Int,
        of words: [LyricWord],
        readings: [String?]
    ) -> (words: [LyricWord], readings: [String?]) {
        var used = 0
        for (index, word) in words.enumerated() {
            used += word.text.count
            if used > max(1, limit) {
                let ellipsis = LyricWord(text: "…", start: word.start, end: word.end)
                return (Array(words[..<index]) + [ellipsis], Array(readings[..<index]) + [nil])
            }
        }
        return (words, readings)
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

    // MARK: - Timing

    private func activateTimer() {
        guard displayTimer == nil, isPlaying || transition != nil else { return }
        displayTimer = FrameTicker(view: self) { [weak self] time in
            self?.renderFrame(at: time)
        }
    }

    private func stopTimer() {
        displayTimer?.invalidate()
        displayTimer = nil
    }

    private func interpolatedPosition(at now: CFTimeInterval) -> TimeInterval {
        basePosition + (isPlaying ? max(0, now - sampledAt) : 0)
    }
}
