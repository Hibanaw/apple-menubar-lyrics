import AppKit
import SwiftUI

/// A word-timed lyric line (and its pronunciation) laid out for the panel: wrapped to the
/// panel's width, measured once and cached, so the list costs nothing to re-evaluate.
///
/// The pronunciation goes above or below the lyric: either aligned, each syllable over its
/// character and lighting up with it (as AMLL shows per-word romanization), or on its own rows.
final class PopoverLineLayout {
    static let mainFont = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let readingFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    /// Space between wrapped lines.
    static let rowSpacing: CGFloat = 2
    /// Readings sit close to their lyric.
    static let readingSpacing: CGFloat = 0

    struct Row {
        let row: KaraokeRow
        let top: CGFloat
        /// Lights up word by word; otherwise shown as a whole.
        let isTimed: Bool
        /// Holds the end of the line: its last held word is emphasized more.
        let endsLine: Bool
    }

    let rows: [Row]
    let height: CGFloat

    private static let cache = NSCache<NSString, PopoverLineLayout>()

    private init(line: LyricLine, reading: String?, below: Bool, aligned: Bool, width: CGFloat) {
        var rows: [Row] = []
        var top: CGFloat = 0
        func add(_ row: KaraokeRow, isTimed: Bool, endsLine: Bool, spacing: CGFloat) {
            if !rows.isEmpty { top += spacing }
            rows.append(Row(row: row, top: top, isTimed: isTimed, endsLine: endsLine))
            top += row.height
        }

        if reading != nil, aligned, let readings = line.wordReadings {
            // Each syllable over (or under) its character, wrapped together.
            let pairs = KaraokeAlignedRows.wrapped(
                words: readings.words, readings: readings.readings,
                font: Self.mainFont, readingFont: Self.readingFont, width: width
            )
            for (index, pair) in pairs.enumerated() {
                let isLast = index == pairs.count - 1
                let ordered = below ? [pair.main, pair.reading] : [pair.reading, pair.main]
                add(ordered[0], isTimed: true, endsLine: isLast, spacing: Self.rowSpacing)
                add(ordered[1], isTimed: true, endsLine: isLast, spacing: Self.readingSpacing)
            }
        } else {
            // The lyric and the pronunciation each wrapped on their own.
            let main = KaraokeRow.wrapped(words: line.words, fallbackText: "", font: Self.mainFont, width: width)
                .map { (row: $0, isTimed: true) }
            var readingRows: [(row: KaraokeRow, isTimed: Bool)] = []
            if let reading {
                let timed = line.pronunciationWords
                let words = timed.isEmpty ? Self.untimedWords(reading) : timed
                readingRows = KaraokeRow.wrapped(
                    words: words, fallbackText: reading, font: Self.readingFont, width: width
                ).map { (row: $0, isTimed: !timed.isEmpty) }
            }
            let groups = below ? [main, readingRows] : [readingRows, main]
            for (groupIndex, group) in groups.enumerated() {
                for (index, item) in group.enumerated() {
                    add(
                        item.row,
                        isTimed: item.isTimed,
                        endsLine: index == group.count - 1,
                        spacing: index == 0 && groupIndex > 0 ? Self.readingSpacing : Self.rowSpacing
                    )
                }
            }
        }
        self.rows = rows
        height = top
    }

    static func layout(
        for line: LyricLine,
        reading: String?,
        below: Bool,
        aligned: Bool,
        width: CGFloat
    ) -> PopoverLineLayout {
        let key = "\(width)|\(below)|\(aligned)|\(line.time)|\(line.text)|\(reading ?? "-")" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let layout = PopoverLineLayout(line: line, reading: reading, below: below, aligned: aligned, width: width)
        cache.setObject(layout, forKey: key)
        return layout
    }

    private static func untimedWords(_ text: String) -> [LyricWord] {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return tokens.indices.map { index in
            LyricWord(text: index < tokens.count - 1 ? tokens[index] + " " : tokens[index], start: 0, end: 0)
        }
    }
}

/// How a panel line is shown; changes animate.
struct PopoverLineState: Equatable {
    var isCurrent: Bool
    /// Already sung (its words rest lifted); otherwise not reached yet.
    var isPast: Bool
    /// Opacity of unlit text: other lines, and the part of the current line not reached yet.
    var dimOpacity: Double
    var blur: CGFloat
    var float: Bool
    var glow: Bool
}

/// Draws a word-timed line with the menu bar's layers (`KaraokeRowLayers`): the current line's
/// words sweep, float, swell and glow like Apple Music's by moving layer properties only, so
/// SwiftUI doesn't redraw the panel on every frame.
struct PopoverLineView: NSViewRepresentable {
    let layout: PopoverLineLayout
    let state: PopoverLineState
    let clock: PlaybackClock

    func makeNSView(context: Context) -> PopoverLineNSView {
        PopoverLineNSView()
    }

    func updateNSView(_ view: PopoverLineNSView, context: Context) {
        view.update(layout: layout, state: state, clock: clock)
    }
}

final class PopoverLineNSView: NSView {
    private static let changeDuration: CFTimeInterval = 0.45

    private let content = CALayer()
    private var rows: [(layers: KaraokeRowLayers, isTimed: Bool)] = []
    private var builtLayout: PopoverLineLayout?
    private var builtColors: KaraokeColors?
    private var builtScale: CGFloat = 0
    private var builtFloat = true

    private var layout: PopoverLineLayout?
    private var state: PopoverLineState?
    private var clock = PlaybackClock(position: 0, sampledAt: .distantPast, isPlaying: false)
    private var timer: FrameTicker?
    /// Playback position smoothed across samples (on `CACurrentMediaTime`'s clock): following
    /// each sample exactly would jump the sweep a little four times a second.
    private var basePosition: TimeInterval = 0
    private var baseTime: CFTimeInterval = 0
    private var isFollowing = false
    private var appearanceCheckPending = false

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    // Clicks go to the row's button around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        // The distance blur of other lines is a filter on the content layer.
        layerUsesCoreImageFilters = true
        content.anchorPoint = .zero
        layer?.addSublayer(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    func update(layout: PopoverLineLayout, state: PopoverLineState, clock: PlaybackClock) {
        let previous = self.state
        self.layout = layout
        self.state = state
        if clock != self.clock {
            self.clock = clock
            follow(clock)
        }
        rebuildIfNeeded()

        CATransaction.begin()
        if let previous, previous.isCurrent != state.isCurrent || previous.dimOpacity != state.dimOpacity {
            // The line that moves on fades back to dim while the next one brightens.
            CATransaction.setAnimationDuration(previous.isCurrent != state.isCurrent ? Self.changeDuration : 0.25)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        applyOpacities()
        CATransaction.commit()
        applyBlur(state.blur, animated: previous != nil && previous?.blur != state.blur)

        updateTimer()
        if timer == nil {
            // Otherwise the next frame shows the change; rendering now, a little before the time
            // that frame is due, would step the sweep back.
            renderFrame()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuildIfNeeded()
        updateTimer()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuildIfNeeded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Checked once the appearance settles, so a passing change doesn't rebuild for nothing.
        guard !appearanceCheckPending else { return }
        appearanceCheckPending = true
        DispatchQueue.main.async { [weak self] in
            self?.appearanceCheckPending = false
            self?.rebuildIfNeeded()
        }
    }

    // MARK: - Layers

    private func rebuildIfNeeded() {
        guard let layout, let state else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let colors = KaraokeColors.resolve(active: .labelColor, inactive: .labelColor, in: effectiveAppearance)
        guard layout !== builtLayout || colors != builtColors || scale != builtScale || state.float != builtFloat else { return }
        builtLayout = layout
        builtColors = colors
        builtScale = scale
        builtFloat = state.float

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rows.forEach { $0.layers.layer.removeFromSuperlayer() }
        rows = []
        for item in layout.rows {
            let layers = KaraokeRowLayers.make(
                row: item.row,
                top: item.top,
                colors: colors,
                scale: scale,
                sweeps: item.isTimed,
                float: state.float,
                // Untimed text is drawn dim, and brightened as a whole on the current line.
                staticPiece: .init(color: colors.active, fraction: 0),
                // Sung lines fade back to dim: the dim text stays under the lit text.
                keepsDim: true,
                endsLine: item.endsLine
            )
            content.addSublayer(layers.layer)
            rows.append((layers, item.isTimed))
        }
        content.frame = CGRect(x: 0, y: 0, width: max(bounds.width, 1), height: layout.height)
        applyOpacities()
        CATransaction.commit()
        renderFrame()
    }

    private func applyOpacities() {
        guard let state else { return }
        for row in rows {
            let dim = row.isTimed || !state.isCurrent ? state.dimOpacity : 1
            for word in row.layers.words {
                word.setDimOpacity(Float(dim))
                // Only the current line shows lit words.
                word.setHighlight(state.isCurrent ? 1 : 0)
            }
        }
    }

    private func applyBlur(_ radius: CGFloat, animated: Bool) {
        let current = (content.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat) ?? 0
        guard radius != current else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak content] in
            // A filter costs an offscreen pass even at zero; drop it once the blur is gone.
            if let content, (content.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat ?? 0) == 0 {
                content.filters = nil
            }
        }
        if content.filters == nil, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.name = "blur"
            blur.setValue(0, forKey: kCIInputRadiusKey)
            content.filters = [blur]
        }
        content.setValue(radius, forKeyPath: "filters.blur.inputRadius")
        if animated {
            let animation = CABasicAnimation(keyPath: "filters.blur.inputRadius")
            animation.fromValue = current
            animation.toValue = radius
            animation.duration = Self.changeDuration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            content.add(animation, forKey: "blur")
        }
        CATransaction.commit()
    }

    // MARK: - Frames

    private func follow(_ clock: PlaybackClock) {
        let now = CACurrentMediaTime()
        let sampled = clock.position(at: Date())
        let estimated = smoothedPosition(at: now)
        let error = sampled - estimated
        // Ease into small differences; jump to seeks and pauses.
        if isFollowing, clock.isPlaying, abs(error) < 0.75 {
            basePosition = estimated + error * 0.06
        } else {
            basePosition = sampled
        }
        baseTime = now
        isFollowing = clock.isPlaying
    }

    private func smoothedPosition(at time: CFTimeInterval) -> TimeInterval {
        basePosition + (isFollowing ? max(0, time - baseTime) : 0)
    }

    private func renderFrame(at time: CFTimeInterval = CACurrentMediaTime()) {
        guard let state else { return }
        let position: TimeInterval
        if state.isCurrent {
            position = smoothedPosition(at: time)
           
        } else {
            position = state.isPast ? .infinity : -.infinity
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for row in rows {
            for word in row.layers.words {
                word.update(position: position, glowEnabled: state.glow)
            }
        }
        CATransaction.commit()
    }

    private func updateTimer() {
        let runs = window != nil && state?.isCurrent == true && clock.isPlaying
        if runs, timer == nil {
            timer = FrameTicker(view: self) { [weak self] time in
                self?.renderFrame(at: time)
            }
        } else if !runs {
            timer?.invalidate()
            timer = nil
        }
    }
}
