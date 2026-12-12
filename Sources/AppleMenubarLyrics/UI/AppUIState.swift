import AppKit
import Combine
import SwiftUI

@MainActor
final class AppUIState: ObservableObject {
    // MARK: - Live playback & lyrics state

    @Published var status: AppStatus = .idle
    @Published var currentTrack: TrackInfo?
    @Published var currentLyrics: LyricsDocument?
    @Published var artworkImage: NSImage?

    // MARK: - Preferences

    @Published var appLanguage: AppLanguage = AppPreferences.appLanguage
    @Published var menuBarActiveColor: Color = Color(nsColor: AppPreferences.menuBarLyricsActiveColor)
    @Published var menuBarInactiveColor: Color = Color(nsColor: AppPreferences.menuBarLyricsInactiveColor)
    @Published var menuBarSimulateWordTiming: Bool = AppPreferences.menuBarLyricsSimulateWordTiming

    @Published var exportIncludeTranslation: Bool = AppPreferences.exportIncludeTranslation
    @Published var exportIncludeTransliteration: Bool = AppPreferences.exportIncludeTransliteration

    // MARK: - Callbacks to AppDelegate / Controllers

    /// Redraw the menu bar lyrics after a color or word-timing preference changes.
    var onMenuBarStyleChanged: (() -> Void)?

    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onOpenMusic: (() -> Void)?
    var onRefreshLyrics: (() -> Void)?
    var onExportLyrics: ((LyricsExportFormat) -> Void)?
    var onCopyLyrics: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenAutomationSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    // MARK: - Artwork loading

    private var loadedArtworkURL: URL?
    private var artworkTask: URLSessionDataTask?
    private var artworkCache: [URL: NSImage] = [:]

    deinit {
        artworkTask?.cancel()
    }

    func apply(status: AppStatus) {
        self.status = status
        switch status {
        case .idle, .musicNotRunning, .stopped, .error:
            currentTrack = nil
            currentLyrics = nil
            updateArtwork(url: nil)

        case .loadingLyrics(let track):
            currentTrack = track
            currentLyrics = nil

        case .showing(let track, let lyrics, _):
            currentTrack = track
            currentLyrics = lyrics
            updateArtwork(url: lyrics.artworkURL)

        case .noLyrics(let track):
            currentTrack = track
            currentLyrics = nil
            updateArtwork(url: nil)
        }
    }

    func updateTrackProgress(_ track: TrackInfo) {
        currentTrack = track
    }

    func updateArtwork(url: URL?) {
        guard loadedArtworkURL != url else { return }
        loadedArtworkURL = url
        artworkTask?.cancel()
        artworkTask = nil

        guard let url else {
            artworkImage = nil
            return
        }
        if let cached = artworkCache[url] {
            artworkImage = cached
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 10
        artworkTask = URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                guard let self, self.loadedArtworkURL == url else { return }
                if self.artworkCache.count > 24 {
                    self.artworkCache.removeAll()
                }
                self.artworkCache[url] = image
                self.artworkImage = image
            }
        }
        artworkTask?.resume()
    }

    // MARK: - Preference mutations

    func setAppLanguage(_ language: AppLanguage) {
        appLanguage = language
        AppPreferences.appLanguage = language
        objectWillChange.send()
    }

    func setMenuBarActiveColor(_ color: Color) {
        menuBarActiveColor = color
        AppPreferences.menuBarLyricsActiveColor = NSColor(color)
        onMenuBarStyleChanged?()
    }

    func setMenuBarInactiveColor(_ color: Color) {
        menuBarInactiveColor = color
        AppPreferences.menuBarLyricsInactiveColor = NSColor(color)
        onMenuBarStyleChanged?()
    }

    func resetMenuBarColors() {
        AppPreferences.resetMenuBarLyricsColors()
        menuBarActiveColor = Color(nsColor: AppPreferences.defaultMenuBarLyricsActiveColor)
        menuBarInactiveColor = Color(nsColor: AppPreferences.defaultMenuBarLyricsInactiveColor)
        onMenuBarStyleChanged?()
    }

    func setMenuBarSimulateWordTiming(_ enabled: Bool) {
        menuBarSimulateWordTiming = enabled
        AppPreferences.menuBarLyricsSimulateWordTiming = enabled
        onMenuBarStyleChanged?()
    }

    func setExportIncludeTranslation(_ enabled: Bool) {
        exportIncludeTranslation = enabled
        AppPreferences.exportIncludeTranslation = enabled
    }

    func setExportIncludeTransliteration(_ enabled: Bool) {
        exportIncludeTransliteration = enabled
        AppPreferences.exportIncludeTransliteration = enabled
    }
}
