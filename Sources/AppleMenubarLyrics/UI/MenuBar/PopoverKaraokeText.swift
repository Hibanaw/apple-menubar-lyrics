import SwiftUI

/// Where a line is relative to playback, for its word highlight.
enum KaraokePhase: Equatable {
    /// Not reached yet: every word dim and resting low.
    case upcoming
    /// Being sung, at this position.
    case singing(TimeInterval)
    /// Already sung: every word lit and lifted (the row fades it back to dim).
    case sung
}

/// Visual settings shared with the menu bar's word highlight.
struct KaraokeStyle: Equatable {
    var font: Font
    var fontSize: CGFloat
    /// Opacity of words not sung yet.
    var dimOpacity: Double
    /// How bright the sung words are drawn, 0…1; animates when a line stops being current.
    var highlight: Double
    var float: Bool
    var glow: Bool
}

/// A line drawn word by word like Apple Music (and the menu bar): each word sweeps from dim to
/// bright with a soft leading edge, rises a little as it is sung, and long held words swell
/// (and glow on a dark background). Wraps onto as many lines as it needs.
@available(macOS 13.0, *)
struct KaraokeWordsView: View {
    let words: [LyricWord]
    let phase: KaraokePhase
    let style: KaraokeStyle

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        WordFlowLayout {
            ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                wordView(word)
            }
        }
    }

    private func wordView(_ word: LyricWord) -> some View {
        let state = WordState(word: word, phase: phase, glowEnabled: style.glow)
        let lift = style.float ? style.fontSize * 0.1 : 0
        let text = Text(word.text).font(style.font)
        let glow = colorScheme == .dark ? state.emphasis : 0
        return text
            .foregroundStyle(Color.primary.opacity(style.dimOpacity))
            .overlay(
                text
                    .foregroundStyle(Color.primary)
                    .mask(Self.sweepMask(fraction: state.fraction, feather: state.feather))
                    .opacity(style.highlight)
                    .shadow(color: Color.white.opacity(0.85 * glow), radius: 6 * glow)
            )
            .scaleEffect(1 + 0.07 * state.emphasis)
            .offset(y: lift * (0.5 - state.floated))
    }

    /// Opaque up to the sweep's leading edge, fading to clear over `feather` (fractions of the
    /// word's width); the edge enters from the left and leaves at the right.
    private static func sweepMask(fraction: Double, feather: Double) -> LinearGradient {
        let edge = (1 + feather) * fraction
        return LinearGradient(
            colors: [.white, .clear],
            startPoint: UnitPoint(x: edge - feather, y: 0.5),
            endPoint: UnitPoint(x: edge, y: 0.5)
        )
    }
}

/// One word's highlight state, computed the same way as in the menu bar.
private struct WordState {
    /// How much of the word is lit, 0…1.
    var fraction: Double = 0
    /// How far it has risen, 0…1.
    var floated: Double = 0
    /// Swell (and glow) of a long held word, 0…1.
    var emphasis: Double = 0
    /// Width of the sweep's soft edge as a fraction of the word: about half a CJK character.
    var feather: Double

    init(word: LyricWord, phase: KaraokePhase, glowEnabled: Bool) {
        let visible = word.text.trimmingCharacters(in: .whitespaces).count
        feather = min(0.6, 0.6 / Double(max(1, visible)))
        switch phase {
        case .upcoming:
            break
        case .sung:
            fraction = 1
            floated = 1
        case .singing(let position):
            let duration = word.end - word.start
            fraction = min(1, max(0, (position - word.start) / max(0.01, duration)))
            // Rise over the word's sung time (at least 0.4 s), easing out.
            let progress = min(1, max(0, (position - word.start) / max(0.4, duration)))
            floated = 1 - pow(1 - progress, 3)
            // Long held words swell while sung, peaking halfway.
            if glowEnabled, duration >= 1, visible <= 8, position > word.start, position < word.end + 0.3 {
                let t = min(1, max(0, (position - word.start) / (duration + 0.3)))
                emphasis = sin(.pi * t) * min(1, (duration - 0.8) / 1.2)
            }
        }
    }
}

/// Lays words out left to right, wrapping to a new line when the next one doesn't fit.
/// Offsets and scale applied to the words don't move their neighbours.
@available(macOS 13.0, *)
private struct WordFlowLayout: Layout {
    var lineSpacing: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(subviews, maxWidth: proposal.width ?? .infinity)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for (index, size) in zip(line.indices, line.sizes) {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if !line.indices.isEmpty, line.width + size.width > maxWidth {
                lines.append(line)
                line = Line()
            }
            line.indices.append(index)
            line.sizes.append(size)
            line.width += size.width
            line.height = max(line.height, size.height)
        }
        if !line.indices.isEmpty {
            lines.append(line)
        }
        return lines
    }
}
