import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var state: AppUIState
    let onDismiss: () -> Void

    @State private var isDraggingSlider = false
    @State private var dragPosition: Double = 0

    private var activeTrack: TrackInfo? { state.currentTrack }

    private var displayedLyrics: LyricsDocument? {
        guard let lyrics = state.currentLyrics else { return nil }
        let hasText = !lyrics.lines.isEmpty || !(lyrics.plainText ?? "").isEmpty
        return hasText ? lyrics : nil
    }

    private var hasPronunciation: Bool {
        state.currentLyrics?.lines.contains { !($0.transliteration ?? "").isEmpty } ?? false
    }

    /// Shown in place of the lyrics while a track has none to show yet.
    private var lyricsPlaceholder: String? {
        switch state.status {
        case .loadingLyrics:
            return L("正在载入歌词…", "Loading lyrics…")
        case .noLyrics, .showing:
            return L("这首歌没有歌词", "No lyrics for this song")
        default:
            return nil
        }
    }

    private var playbackClock: PlaybackClock {
        PlaybackClock(
            position: activeTrack?.position ?? 0,
            sampledAt: state.positionSampledAt,
            isPlaying: activeTrack?.state == .playing
        )
    }

    /// Same position the menu bar uses to pick its line, so both show the same line.
    private var lyricsPosition: TimeInterval {
        guard let track = activeTrack else { return 0 }
        return track.position + (track.state == .playing ? state.menuBarLeadTime : 0)
    }

    var body: some View {
        VStack(spacing: 10) {
            playerCard
            if let lyrics = displayedLyrics {
                PopoverLyricsView(
                    lyrics: lyrics,
                    position: lyricsPosition,
                    clock: playbackClock,
                    openCount: state.popoverOpenCount,
                    showsPronunciation: state.menuBarShowPronunciation,
                    pronunciationPosition: state.menuBarPronunciationPosition,
                    alignsPronunciation: state.menuBarAlignPronunciation,
                    wordFloat: state.menuBarWordFloat,
                    wordGlow: state.menuBarWordGlow
                ) { time in
                    state.onSeek?(time)
                }
            } else if let placeholder = lyricsPlaceholder {
                // Same height as the lyrics, so the panel doesn't jump while a new song loads.
                Text(placeholder)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.32))
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: PopoverLyricsView.height)
            }
            footerActionBar
        }
        .padding(12)
        .frame(width: 326)
        .popoverBackground()
        .noFocusRing()
        .id(state.appLanguage)
    }

    // MARK: - Now Playing card

    /// Laid out like the system Now Playing module: artwork on the left, then title,
    /// "Artist — Album", the transport controls and the progress bar.
    private var playerCard: some View {
        HStack(spacing: 14) {
            artworkThumbnail
                .onTapGesture {
                    onDismiss()
                    state.onOpenMusic?()
                }

            VStack(alignment: .leading, spacing: 0) {
                Text(playerTitle)
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Text(playerSubtitle)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)

                Spacer(minLength: 4)
                transportControls
                Spacer(minLength: 4)
                progressBar
            }
            .frame(height: Self.artworkSize)
        }
        .padding(12)
        .cardChrome()
    }

    private static let artworkSize: CGFloat = 92

    private var artworkThumbnail: some View {
        Group {
            if let artwork = state.artworkImage {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.25), Color.primary.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: Self.artworkSize, height: Self.artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        .help(L("打开 Apple Music", "Open Apple Music"))
    }

    private var transportControls: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            transportButton(symbol: "backward.fill", size: 17, help: L("上一首", "Previous Track")) {
                state.onPreviousTrack?()
            }
            Spacer(minLength: 0)
            transportButton(
                symbol: activeTrack?.state == .playing ? "pause.fill" : "play.fill",
                size: 23,
                help: activeTrack?.state == .playing ? L("暂停", "Pause") : L("播放", "Play")
            ) {
                state.onTogglePlayPause?()
            }
            Spacer(minLength: 0)
            transportButton(symbol: "forward.fill", size: 17, help: L("下一首", "Next Track")) {
                state.onNextTrack?()
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.primary.opacity(0.85))
        .disabled(activeTrack == nil)
        .opacity(activeTrack == nil ? 0.45 : 1)
    }

    private func transportButton(symbol: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 34, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var progressBar: some View {
        let duration = max(activeTrack?.duration ?? 0, 0)
        let current = isDraggingSlider ? dragPosition : min(duration, max(0, activeTrack?.position ?? 0))
        let fraction = duration > 0 ? min(1, max(0, current / duration)) : 0

        return VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.18))
                        .frame(height: 5)
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(5, geo.size.width * fraction), height: 5)
                }
                .frame(height: 12)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            isDraggingSlider = true
                            let ratio = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            dragPosition = duration * ratio
                        }
                        .onEnded { value in
                            guard duration > 0 else { return }
                            let ratio = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            let target = duration * ratio
                            dragPosition = target
                            isDraggingSlider = false
                            state.onSeek?(target)
                        }
                )
            }
            .frame(height: 12)
            .disabled(duration <= 0)

            HStack {
                Text(formatTime(current))
                Spacer()
                Text("\u{2212}" + formatTime(max(0, duration - current)))
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Footer Action Bar

    private var footerActionBar: some View {
        footerGlassContainer {
            HStack(spacing: 6) {
                FooterIconButton(symbol: "arrow.clockwise", label: L("刷新", "Refresh")) {
                    state.onRefreshLyrics?()
                }

                Spacer()

                FooterIconButton(
                    symbol: "character.phonetic",
                    label: L("注音", "Phonetic"),
                    isOn: state.menuBarShowPronunciation && hasPronunciation
                ) {
                    state.setMenuBarShowPronunciation(!state.menuBarShowPronunciation)
                }
                .disabled(!hasPronunciation)
                .opacity(hasPronunciation ? 1 : 0.45)
                .help(hasPronunciation
                    ? L("在菜单栏和歌词里显示发音", "Show pronunciation in the menu bar and lyrics")
                    : L("这首歌没有发音", "This song has no pronunciation"))

                FooterIconButton(symbol: "gearshape", label: L("设置", "Settings")) {
                    onDismiss()
                    state.onOpenSettings?()
                }

                Button {
                    onDismiss()
                    state.onQuit?()
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 24)
                        .footerChrome(isOn: false)
                }
                .buttonStyle(.plain)
                .help(L("退出 Apple Menubar Lyrics", "Quit Apple Menubar Lyrics"))
            }
        }
    }

    /// Lets the footer's glass buttons render and blend as one group.
    @ViewBuilder
    private func footerGlassContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { content() }
        } else {
            content()
        }
    }

    // MARK: - Helpers

    private var playerTitle: String {
        if let track = activeTrack, !track.title.isEmpty {
            return track.title
        }
        return "Apple Menubar Lyrics"
    }

    private var playerSubtitle: String {
        switch state.status {
        case .idle:
            return L("未播放歌曲", "Not Playing")
        case .musicNotRunning:
            return L("打开“音乐”并开始播放", "Open Music to start")
        case .stopped:
            return L("播放已停止", "Playback Stopped")
        case .loadingLyrics(let track), .showing(let track, _, _), .noLyrics(let track):
            let parts = [track.artist, track.album].filter { !$0.isEmpty }
            if parts.isEmpty {
                return track.state == .paused ? L("已暂停", "Paused") : L("正在播放", "Playing")
            }
            return parts.joined(separator: " \u{2014} ")
        case .error(let message):
            return message
        }
    }

    /// Minutes and seconds with two digits each, as the system Now Playing module shows them.
    private func formatTime(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time.rounded(.down)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct FooterIconButton: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .footerChrome(isOn: isOn)
        }
        .buttonStyle(.plain)
    }

    /// On glass an "on" button is filled with the accent color, so its label is white
    /// (blue on blue would be unreadable); the older light fill keeps an accent label.
    private var foreground: Color {
        guard isOn else { return .primary }
        if #available(macOS 26.0, *) {
            return .white
        }
        return .accentColor
    }
}

private extension View {
    /// On macOS 26 and later the content sits in a Liquid Glass panel, so it stays clear;
    /// earlier systems get a frosted material inside the popover.
    @ViewBuilder
    func popoverBackground() -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            self.background(.regularMaterial)
        }
    }

    /// Clicking a button should not leave a keyboard focus ring around it.
    @ViewBuilder
    func noFocusRing() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }

    /// The Now Playing card: a glass tile like a Control Center module where available.
    @ViewBuilder
    func cardChrome() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
                .background(shape.fill(Color.primary.opacity(0.06)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    /// Footer buttons: interactive Liquid Glass where available, a light fill otherwise.
    @ViewBuilder
    func footerChrome(isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(
                isOn ? .regular.tint(Color.accentColor).interactive() : .regular.interactive(),
                in: shape
            )
        } else {
            self.background(shape.fill(isOn ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06)))
        }
    }
}
