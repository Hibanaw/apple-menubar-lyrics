import AppKit
import SwiftUI

/// Playback time between samples: the last sampled position and when it was taken.
struct PlaybackClock: Equatable {
    let position: TimeInterval
    let sampledAt: Date
    let isPlaying: Bool

    func position(at date: Date) -> TimeInterval {
        position + (isPlaying ? max(0, date.timeIntervalSince(sampledAt)) : 0)
    }
}

/// The full lyrics in the popover, styled like Apple Music's lyrics view: large bold lines,
/// the current one bright with its words lighting up as they are sung, the others dimmed and
/// blurred by distance. The current line stays in the upper middle; clicking a line seeks to it.
struct PopoverLyricsView: View {
    /// About three lines; also the height of the loading and no-lyrics placeholder.
    static let height: CGFloat = 112

    let lyrics: LyricsDocument
    /// Picks the current line, already including the lead used by the menu bar.
    let position: TimeInterval
    /// Drives the word highlight of the current line, without the lead.
    let clock: PlaybackClock
    /// Changes every time the popover opens, to jump straight to the current line.
    let openCount: Int
    /// Show each line's pronunciation with it, when the song has one.
    let showsPronunciation: Bool
    let pronunciationPosition: PronunciationPosition
    /// Each syllable over (or under) its character.
    let alignsPronunciation: Bool
    /// Same word effects as the menu bar.
    let wordFloat: Bool
    let wordGlow: Bool
    let onSeek: (TimeInterval) -> Void

    @StateObject private var follow = ScrollFollow()
    /// Pointer over the list: like Apple Music, the blur clears so every line is readable.
    @State private var isHovering = false

    /// Where the current line sits: in the upper middle, like Apple Music, so the next
    /// lines are visible below it.
    private static let focusAnchor = UnitPoint(x: 0.5, y: 0.3)

    /// Width of a line's text: the popover's content width less the row's padding.
    static let textWidth: CGFloat = 326 - 12 * 2 - LyricRow.horizontalPadding * 2

    private var currentIndex: Int? {
        lyrics.isSynced ? lyrics.lineIndex(at: position) : nil
    }

    private var rows: [String] {
        let texts = lyrics.lines.map(\.text)
        if !texts.isEmpty { return texts }
        return (lyrics.plainText ?? "").components(separatedBy: .newlines)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, text in
                        LyricRow(
                            text: text,
                            reading: reading(at: index),
                            readingBelow: pronunciationPosition == .below,
                            karaoke: karaoke(at: index),
                            distance: distance(from: index),
                            isPast: (currentIndex ?? -1) > index,
                            isFocused: !isHovering,
                            isSeekable: lyrics.isSynced
                        ) {
                            guard lyrics.lines.indices.contains(index) else { return }
                            follow.resume()
                            onSeek(lyrics.lines[index].time)
                        }
                        .id(index)
                    }
                }
                // Room above and below so the first and last lines can sit in the middle.
                .padding(.vertical, Self.height / 2 - 14)
            }
            .frame(height: Self.height)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.1),
                        .init(color: .black, location: 0.9),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onHover { hovering in
                follow.isPointerInside = hovering
                withAnimation(.easeInOut(duration: 0.25)) {
                    isHovering = hovering
                }
            }
            .onChange(of: currentIndex) { newIndex in
                // Use the new value: `self` in this closure is still the previous view, whose
                // `currentIndex` is the line that just ended.
                if !follow.isUserBrowsing {
                    scroll(proxy, to: newIndex, animated: true)
                }
            }
            .onChange(of: showsPronunciation) { _ in
                // Rows change height; put the current line back where it belongs.
                scrollToCurrentAfterLayout(proxy)
            }
            .onChange(of: alignsPronunciation) { _ in
                scrollToCurrentAfterLayout(proxy)
            }
            .onChange(of: openCount) { _ in
                follow.resume()
                scrollToCurrentAfterLayout(proxy)
            }
            .onAppear {
                scrollToCurrentAfterLayout(proxy)
            }
        }
    }

    /// Lines away from the current one; `nil` for lyrics without timing.
    private func distance(from index: Int) -> Int? {
        guard lyrics.isSynced else { return nil }
        guard let currentIndex else { return index + 1 }
        return abs(index - currentIndex)
    }

    /// Word timing for a line, when the lyrics have it.
    private func karaoke(at index: Int) -> KaraokeTiming? {
        guard lyrics.hasKaraoke, lyrics.lines.indices.contains(index) else { return nil }
        let line = lyrics.lines[index]
        guard !line.words.isEmpty else { return nil }
        let reading = reading(at: index)
        return KaraokeTiming(
            layout: PopoverLineLayout.layout(
                for: line,
                reading: reading,
                below: pronunciationPosition == .below,
                aligned: alignsPronunciation,
                width: Self.textWidth
            ),
            clock: clock,
            float: wordFloat,
            glow: wordGlow
        )
    }

    private func reading(at index: Int) -> String? {
        guard showsPronunciation, lyrics.lines.indices.contains(index),
              let reading = lyrics.lines[index].transliteration?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reading.isEmpty else { return nil }
        return reading
    }

    /// When the popover opens its size is still settling; scrolling right away lands off-center.
    private func scrollToCurrentAfterLayout(_ proxy: ScrollViewProxy) {
        let index = currentIndex
        scroll(proxy, to: index, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            scroll(proxy, to: index, animated: false)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to currentIndex: Int?, animated: Bool) {
        guard let index = currentIndex ?? (lyrics.isSynced ? 0 : nil) else { return }
        if animated {
            // A soft spring, like Apple Music's lyrics scrolling.
            withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                proxy.scrollTo(index, anchor: Self.focusAnchor)
            }
        } else {
            proxy.scrollTo(index, anchor: Self.focusAnchor)
        }
    }
}

/// Like Apple Music, the list stops following playback only when the user actually scrolls
/// it, and picks up again a few seconds later (or right away after they click a line).
private final class ScrollFollow: ObservableObject {
    private static let pause: TimeInterval = 3

    var isPointerInside = false
    private var lastUserScroll = Date.distantPast
    private var monitor: Any?

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            if let self, self.isPointerInside {
                self.lastUserScroll = Date()
            }
            return event
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    var isUserBrowsing: Bool {
        Date().timeIntervalSince(lastUserScroll) < Self.pause
    }

    func resume() {
        lastUserScroll = .distantPast
    }
}

/// What a row needs to light up its words.
private struct KaraokeTiming {
    /// The line and its pronunciation (when shown), laid out once.
    let layout: PopoverLineLayout
    let clock: PlaybackClock
    let float: Bool
    let glow: Bool
}

private struct LyricRow: View {
    let text: String
    let reading: String?
    let readingBelow: Bool
    let karaoke: KaraokeTiming?
    /// Lines away from the current one, or `nil` when the lyrics have no timing.
    let distance: Int?
    let isPast: Bool
    /// Dim and blur lines away from the current one (off while the pointer is over the list).
    let isFocused: Bool
    let isSeekable: Bool
    let action: () -> Void

    @State private var isHovering = false

    static let horizontalPadding: CGFloat = 8

    /// Unsung text: other lines, and the part of the current line not reached yet.
    private static let dimOpacity: Double = 0.32

    private static let readingFont = Font(PopoverLineLayout.readingFont)
    private static let lineFont = Font(PopoverLineLayout.mainFont)

    private var displayText: String {
        text.trimmingCharacters(in: .whitespaces).isEmpty ? "♪" : text
    }

    private var isCurrent: Bool { distance == 0 }

    /// Brightness of text drawn as a whole (lines without word timing).
    private var opacity: Double {
        guard let distance else { return 0.8 }
        if distance == 0 { return 1 }
        return restingOpacity
    }

    /// Lines other than the current one; a little brighter while the pointer is over the list.
    private var restingOpacity: Double {
        isFocused ? Self.dimOpacity : 0.5
    }

    private var blur: CGFloat {
        guard isFocused, let distance, distance > 0 else { return 0 }
        return min(2.4, 0.6 + CGFloat(distance - 1) * 0.9)
    }

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.horizontalPadding)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(isHovering && isSeekable ? 0.08 : 0))
                )
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.25), value: isFocused)
        }
        .buttonStyle(.plain)
        .disabled(!isSeekable)
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var content: some View {
        if let karaoke {
            // Drawn with layers: the current line's words light up without SwiftUI redrawing
            // the panel every frame. The view fades, dims and blurs itself.
            PopoverLineView(
                layout: karaoke.layout,
                state: PopoverLineState(
                    isCurrent: isCurrent,
                    isPast: isPast,
                    dimOpacity: isCurrent ? Self.dimOpacity : restingOpacity,
                    blur: blur,
                    float: karaoke.float,
                    glow: karaoke.glow
                ),
                clock: karaoke.clock
            )
            .frame(height: karaoke.layout.height)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                if let reading, !readingBelow {
                    Text(reading).font(Self.readingFont)
                }
                Text(displayText).font(Self.lineFont)
                if let reading, readingBelow {
                    Text(reading).font(Self.readingFont)
                }
            }
            .foregroundStyle(Color.primary.opacity(opacity))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .blur(radius: blur)
            // When the current line moves on, it dims and the next line brightens.
            .animation(.easeInOut(duration: 0.45), value: distance)
        }
    }
}
