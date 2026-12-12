import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var state: AppUIState
    let onDismiss: () -> Void

    @State private var isDraggingSlider = false
    @State private var dragPosition: Double = 0

    private var activeTrack: TrackInfo? { state.currentTrack }
    private var hasExportableLyrics: Bool {
        guard let lyrics = state.currentLyrics else { return false }
        return LyricsExportFormat.plainText.isAvailable(for: lyrics)
    }

    var body: some View {
        VStack(spacing: 12) {
            playerCard
            Divider().opacity(0.6)
            footerActionBar
        }
        .padding(14)
        .frame(width: 326)
        .background(.regularMaterial)
        .id(state.appLanguage)
    }

    // MARK: - Mini Player Card

    private var playerCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                artworkThumbnail
                    .onTapGesture {
                        onDismiss()
                        state.onOpenMusic?()
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text(playerTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(playerSubtitle)
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        transportButton(symbol: "backward.fill", size: 13, help: L("上一首", "Previous Track")) {
                            state.onPreviousTrack?()
                        }
                        transportButton(
                            symbol: activeTrack?.state == .playing ? "pause.fill" : "play.fill",
                            size: 16,
                            help: activeTrack?.state == .playing ? L("暂停", "Pause") : L("播放", "Play")
                        ) {
                            state.onTogglePlayPause?()
                        }
                        transportButton(symbol: "forward.fill", size: 13, help: L("下一首", "Next Track")) {
                            state.onNextTrack?()
                        }
                    }
                    .padding(.top, 4)
                    .disabled(activeTrack == nil)
                    .opacity(activeTrack == nil ? 0.45 : 1)
                }
                Spacer(minLength: 0)
            }

            progressBar
        }
        .padding(12)
        .background {
            ZStack {
                Color.primary.opacity(0.06)
                if let artwork = state.artworkImage {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 28)
                        .opacity(0.24)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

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
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 60, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .help(L("打开 Apple Music", "Open Apple Music"))
    }

    private func transportButton(symbol: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var progressBar: some View {
        let duration = max(activeTrack?.duration ?? 0, 0)
        let current = isDraggingSlider ? dragPosition : min(duration, max(0, activeTrack?.position ?? 0))
        let fraction = duration > 0 ? min(1, max(0, current / duration)) : 0

        return VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                        .frame(height: 4)
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(4, geo.size.width * fraction), height: 4)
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
                Text("-\(formatTime(max(0, duration - current)))")
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Footer Action Bar

    private var footerActionBar: some View {
        HStack(spacing: 8) {
            FooterIconButton(symbol: "arrow.clockwise", label: L("刷新", "Refresh")) {
                state.onRefreshLyrics?()
            }

            Menu {
                ForEach(LyricsExportFormat.allCases, id: \.rawValue) { format in
                    Button(L("导出为 \(format.title)…", "Export as \(format.title)…")) {
                        onDismiss()
                        state.onExportLyrics?(format)
                    }
                    .disabled(!(state.currentLyrics.map { format.isAvailable(for: $0) } ?? false))
                }
                Divider()
                Button(L("拷贝纯文本歌词", "Copy Plain Lyrics")) {
                    onDismiss()
                    state.onCopyLyrics?()
                }
                .disabled(!hasExportableLyrics)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L("导出", "Export"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!hasExportableLyrics)

            Spacer()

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
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }
            .buttonStyle(.plain)
            .help(L("退出 Apple Menubar Lyrics", "Quit Apple Menubar Lyrics"))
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
        case .loadingLyrics(let track):
            return track.artist.isEmpty ? L("正在加载歌词…", "Loading lyrics…") : "\(track.artist) · \(L("加载歌词…", "Loading…"))"
        case .showing(let track, _, _), .noLyrics(let track):
            if track.artist.isEmpty {
                return track.state == .paused ? L("已暂停", "Paused") : L("正在播放", "Playing")
            }
            return track.artist
        case .error(let message):
            return message
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct FooterIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }
}
