import AppKit
import Combine
import SwiftUI

@MainActor
final class AppUIState: ObservableObject {
    // MARK: - Live playback & lyrics state

    @Published var status: AppStatus = .idle
    @Published var currentTrack: TrackInfo? {
        didSet { positionSampledAt = Date() }
    }
    /// When `currentTrack` (and its position) was last updated, to interpolate between samples.
    private(set) var positionSampledAt = Date()
    @Published var currentLyrics: LyricsDocument?
    @Published var artworkImage: NSImage?
    /// Bumped each time the popover opens, so its lyrics jump to the current line.
    @Published var popoverOpenCount = 0

    // MARK: - Preferences

    @Published var appLanguage: AppLanguage = AppPreferences.appLanguage
    @Published var menuBarActiveColor: Color = Color(nsColor: AppPreferences.menuBarLyricsActiveColor)
    @Published var menuBarInactiveColor: Color = Color(nsColor: AppPreferences.menuBarLyricsInactiveColor)
    @Published var menuBarSimulateWordTiming: Bool = AppPreferences.menuBarLyricsSimulateWordTiming
    @Published var menuBarAutoWidth: Bool = AppPreferences.menuBarLyricsWidth == nil
    @Published var menuBarWidth: Double = AppPreferences.menuBarLyricsWidth ?? 200
    @Published var menuBarTransition: MenuBarLineTransition = AppPreferences.menuBarLyricsTransition
    @Published var menuBarLeadTime: Double = AppPreferences.menuBarLyricsLeadTime
    @Published var menuBarShowPronunciation: Bool = AppPreferences.menuBarLyricsShowPronunciation
    @Published var menuBarPronunciationPosition: PronunciationPosition = AppPreferences.menuBarLyricsPronunciationPosition
    @Published var menuBarAlignPronunciation: Bool = AppPreferences.menuBarLyricsAlignPronunciation
    @Published var menuBarWordFloat: Bool = AppPreferences.menuBarLyricsWordFloat
    @Published var menuBarWordGlow: Bool = AppPreferences.menuBarLyricsWordGlow


    // MARK: - Callbacks to AppDelegate / Controllers

    /// Redraw the menu bar lyrics after a color or word-timing preference changes.
    var onMenuBarStyleChanged: (() -> Void)?

    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onOpenMusic: (() -> Void)?
    var onRefreshLyrics: (() -> Void)?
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

    func setMenuBarAutoWidth(_ enabled: Bool) {
        menuBarAutoWidth = enabled
        AppPreferences.menuBarLyricsWidth = enabled ? nil : menuBarWidth
        onMenuBarStyleChanged?()
    }

    func setMenuBarWidth(_ width: Double) {
        menuBarWidth = width
        menuBarAutoWidth = false
        AppPreferences.menuBarLyricsWidth = width
        onMenuBarStyleChanged?()
    }

    func setMenuBarTransition(_ transition: MenuBarLineTransition) {
        menuBarTransition = transition
        AppPreferences.menuBarLyricsTransition = transition
        onMenuBarStyleChanged?()
    }

    func setMenuBarLeadTime(_ seconds: Double) {
        menuBarLeadTime = seconds
        AppPreferences.menuBarLyricsLeadTime = seconds
        onMenuBarStyleChanged?()
    }

    func setMenuBarShowPronunciation(_ enabled: Bool) {
        menuBarShowPronunciation = enabled
        AppPreferences.menuBarLyricsShowPronunciation = enabled
        onMenuBarStyleChanged?()
    }

    func setMenuBarPronunciationPosition(_ position: PronunciationPosition) {
        menuBarPronunciationPosition = position
        AppPreferences.menuBarLyricsPronunciationPosition = position
        onMenuBarStyleChanged?()
    }

    func setMenuBarAlignPronunciation(_ enabled: Bool) {
        menuBarAlignPronunciation = enabled
        AppPreferences.menuBarLyricsAlignPronunciation = enabled
        onMenuBarStyleChanged?()
    }

    func setMenuBarWordFloat(_ enabled: Bool) {
        menuBarWordFloat = enabled
        AppPreferences.menuBarLyricsWordFloat = enabled
        onMenuBarStyleChanged?()
    }

    func setMenuBarWordGlow(_ enabled: Bool) {
        menuBarWordGlow = enabled
        AppPreferences.menuBarLyricsWordGlow = enabled
        onMenuBarStyleChanged?()
    }
}
