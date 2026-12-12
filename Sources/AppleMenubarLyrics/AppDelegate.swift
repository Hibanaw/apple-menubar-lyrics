import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let uiState = AppUIState()
    private lazy var menuBar = MenuBarController(state: uiState)
    private lazy var settingsWindow = SettingsWindowController(state: uiState)
    private let playbackMonitor = PlaybackMonitor()
    private let lyricsService = LyricsService()
    private let playbackController = MusicPlaybackController()
    private let logger = DiagnosticLogger.shared

    private var currentTrackKey: String?
    private var latestTrack: TrackInfo?
    private var currentLyrics: LyricsDocument = .empty
    private var isLoadingLyrics = false
    private var showsLoadingState = false
    private var lastLyricsAttempt = Date.distantPast
    private var trackChangedAt = Date.distantPast
    private var forceRefresh = false
    private var lastDisplayedLine: String?
    private var lastTrackKeyForUI: String?
    private var lastLoggedPlaybackState: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.startSession()
        playbackMonitor.onUpdate = { [weak self] result in
            self?.handlePlaybackUpdate(result)
        }

        uiState.onRefreshLyrics = { [weak self] in
            self?.forceRefreshLyrics()
        }
        uiState.onMenuBarStyleChanged = { [weak self] in
            self?.menuBar.reloadStyle()
        }
        uiState.onSeek = { [weak self] position in
            self?.playbackController.seek(to: position) {
                self?.playbackMonitor.sampleNow()
            }
        }
        uiState.onPreviousTrack = { [weak self] in
            self?.playbackController.previousTrack {
                self?.playbackMonitor.sampleNow()
            }
        }
        uiState.onTogglePlayPause = { [weak self] in
            self?.playbackController.togglePlayPause {
                self?.playbackMonitor.sampleNow()
            }
        }
        uiState.onNextTrack = { [weak self] in
            self?.playbackController.nextTrack {
                self?.playbackMonitor.sampleNow()
            }
        }
        uiState.onOpenMusic = { [weak self] in
            self?.openMusic()
        }
        uiState.onOpenSettings = { [weak self] in
            self?.settingsWindow.show()
        }
        uiState.onOpenAutomationSettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(url)
            }
        }
        uiState.onExportLyrics = { [weak self] format in
            self?.exportLyrics(format: format)
        }
        uiState.onCopyLyrics = { [weak self] in
            self?.copyLyrics()
        }
        uiState.onQuit = {
            NSApp.terminate(nil)
        }

        apply(.idle)
        playbackMonitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Application terminating")
        playbackMonitor.stop()
    }

    private func openMusic() {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Music"
        ) else {
            logger.warning("Unable to locate Music.app")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: applicationURL,
            configuration: configuration
        ) { [logger] _, error in
            if let error {
                logger.warning("Unable to open Music.app: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Playback updates

    private func handlePlaybackUpdate(_ result: PlaybackMonitor.Update) {
        switch result {
        case .failure(let error):
            let message = error.localizedDescription
            let isNewError = lastLoggedPlaybackState != "error"
            logPlaybackState("error")
            if isNewError {
                logger.error("Music AppleScript request failed: \(message)")
            }
            if message.localizedCaseInsensitiveContains("not allowed")
                || message.localizedCaseInsensitiveContains("(-1743)")
                || message.localizedCaseInsensitiveContains("authorization") {
                apply(.error("Grant Automation access for Music in System Settings → Privacy & Security → Automation"))
            } else {
                apply(.error(message))
            }

        case .track(let track):
            logPlaybackState("track available")
            latestTrack = track
            handle(track: track)

        case .stopped:
            logPlaybackState("playback stopped")
            latestTrack = nil
            currentTrackKey = nil
            currentLyrics = .empty
            apply(.stopped)

        case .musicNotRunning:
            logPlaybackState("Music.app not running")
            latestTrack = nil
            currentTrackKey = nil
            currentLyrics = .empty
            apply(.musicNotRunning)
        }
    }

    private func handle(track: TrackInfo) {
        let key = track.identityKey
        let trackChanged = currentTrackKey != key

        if trackChanged || forceRefresh {
            logger.info(
                "Lyrics lookup triggered; reason=\(trackChanged ? "track changed" : "manual refresh"); "
                    + "track=\(track.displayName); duration=\(Int(track.duration.rounded()))"
            )
            currentTrackKey = key
            currentLyrics = .empty
            forceRefresh = false
            trackChangedAt = Date()
            loadLyrics(for: track, showLoading: true)
            apply(.loadingLyrics(track))
            return
        }

        let inGracePeriod = Date().timeIntervalSince(trackChangedAt) < 3.5

        if isLoadingLyrics {
            apply((showsLoadingState || inGracePeriod) ? .loadingLyrics(track) : .noLyrics(track))
            return
        }

        if currentLyrics.isSynced, let line = currentLyrics.line(at: track.position) {
            let text = line.text.isEmpty ? track.displayName : line.text
            apply(.showing(track: track, lyrics: currentLyrics, currentLine: text))
        } else if currentLyrics.isSynced {
            apply(.showing(track: track, lyrics: currentLyrics, currentLine: track.displayName))
        } else if let plain = currentLyrics.plainText, !plain.isEmpty {
            apply(.showing(track: track, lyrics: currentLyrics, currentLine: track.displayName))
        } else {
            // Music may write the lyrics response shortly after the track-change
            // notification. Rescan quietly until the local cache catches up.
            let retryInterval: TimeInterval = inGracePeriod ? 1.0 : 2.0
            if Date().timeIntervalSince(lastLyricsAttempt) >= retryInterval {
                loadLyrics(for: track, showLoading: inGracePeriod)
            }
            apply(inGracePeriod ? .loadingLyrics(track) : .noLyrics(track))
        }
    }

    private func loadLyrics(for track: TrackInfo, showLoading: Bool) {
        isLoadingLyrics = true
        showsLoadingState = showLoading
        lastLyricsAttempt = Date()
        let key = track.identityKey

        Task { [lyricsService] in
            let document = await lyricsService.lyrics(for: track)
            await MainActor.run {
                guard self.currentTrackKey == key else { return }
                self.currentLyrics = document
                self.isLoadingLyrics = false
                self.showsLoadingState = false
                if let latestTrack = self.latestTrack,
                   latestTrack.identityKey == key {
                    self.handle(track: latestTrack)
                }
            }
        }
    }

    private func forceRefreshLyrics() {
        logger.info("Manual lyrics refresh requested")
        currentTrackKey = nil
        lastDisplayedLine = nil
        lastTrackKeyForUI = nil
        forceRefresh = true
        playbackMonitor.sampleNow()
    }

    private func logPlaybackState(_ state: String) {
        guard lastLoggedPlaybackState != state else { return }
        lastLoggedPlaybackState = state
        logger.info("Playback state: \(state)")
    }

    private func apply(_ status: AppStatus) {
        // Skip full menu rebuild when the visible lyric line is unchanged.
        if case .showing(let track, let lyrics, let currentLine) = status {
            if lastTrackKeyForUI == track.identityKey, lastDisplayedLine == currentLine {
                menuBar.updateKaraokeProgress(track: track, lyrics: lyrics)
                return
            }
            lastTrackKeyForUI = track.identityKey
            lastDisplayedLine = currentLine
        } else {
            lastDisplayedLine = nil
            lastTrackKeyForUI = nil
        }

        uiState.apply(status: status)
        menuBar.apply(status: status)
    }

    // MARK: - Lyrics export

    private func exportLyrics(format: LyricsExportFormat) {
        guard format.isAvailable(for: currentLyrics) else { return }
        let track = latestTrack
        let text = LyricsExporter.export(
            currentLyrics,
            track: track,
            format: format,
            options: AppPreferences.lyricsExportOptions
        )

        let panel = NSSavePanel()
        panel.title = L("导出歌词", "Export Lyrics")
        panel.nameFieldStringValue = LyricsExporter.suggestedFilename(track: track, format: format)
        panel.allowedContentTypes = [format.contentType]
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                DiagnosticLogger.shared.info("Lyrics exported as \(format.fileExtension): \(url.path)")
            } catch {
                DiagnosticLogger.shared.warning("Lyrics export failed: \(error.localizedDescription)")
                let alert = NSAlert(error: error)
                alert.messageText = L("导出歌词失败", "Failed to Export Lyrics")
                alert.runModal()
            }
        }
    }

    private func copyLyrics() {
        guard LyricsExportFormat.plainText.isAvailable(for: currentLyrics) else { return }
        let text = LyricsExporter.export(
            currentLyrics,
            track: latestTrack,
            format: .plainText,
            options: AppPreferences.lyricsExportOptions
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        DiagnosticLogger.shared.info("Lyrics copied to pasteboard")
    }
}
