import AppKit
import SwiftUI

/// A word-timed lyric line (and its pronunciation) laid out for the panel: wrapped to the
/// panel's width, measured once and cached, so the list costs nothing to re-evaluate.
final class PopoverLineLayout {
    static let mainFont = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let readingFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    /// Space between rows (wrapped lines, and the reading above the lyric).
    static let rowSpacing: CGFloat = 1

    let readingRows: [KaraokeRow]
    /// Whether the reading has syllable timing; otherwise it is shown as a whole.
    let readingIsTimed: Bool
    let mainRows: [KaraokeRow]
    let height: CGFloat

    private static let cache = NSCache<NSString, PopoverLineLayout>()

    private init(main: [LyricWord], reading: String?, readingWords: [LyricWord], width: CGFloat) {
        mainRows = KaraokeRow.wrapped(words: main, fallbackText: "", font: Self.mainFont, width: width)
        if let reading {
            readingIsTimed = !readingWords.isEmpty
            // An untimed reading wraps the same way, word by word, without timing.
            let words = readingIsTimed ? readingWords : Self.untimedWords(reading)
            readingRows = KaraokeRow.wrapped(words: words, fallbackText: reading, font: Self.readingFont, width: width)
        } else {
            readingIsTimed = false
            readingRows = []
        }
        let rows = readingRows + mainRows
        height = rows.map(\.height).reduce(0, +) + Self.rowSpacing * CGFloat(max(0, rows.count - 1))
    }

    static func layout(for line: LyricLine, reading: String?, readingWords: [LyricWord], width: CGFloat) -> PopoverLineLayout {
        let key = "\(width)|\(line.time)|\(line.text)|\(reading ?? "-")|\(readingWords.count)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let layout = PopoverLineLayout(main: line.words, reading: reading, readingWords: readingWords, width: width)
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
        var top: CGFloat = 0
        let all = layout.readingRows.map { ($0, layout.readingIsTimed) } + layout.mainRows.map { ($0, true) }
        for (row, isTimed) in all {
            let layers = KaraokeRowLayers.make(
                row: row,
                top: top,
                colors: colors,
                scale: scale,
                sweeps: isTimed,
                float: state.float,
                // Untimed text is drawn dim, and brightened as a whole on the current line.
                staticPiece: .init(color: colors.active, fraction: 0),
                // Sung lines fade back to dim: the dim text stays under the lit text.
                keepsDim: true
            )
            content.addSublayer(layers.layer)
            rows.append((layers, isTimed))
            top += row.height + PopoverLineLayout.rowSpacing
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
