import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let karaokeTitleView = KaraokeStatusTitleView()
    private let state: AppUIState
    /// Whether the item currently has the track width (rather than a compact, variable one).
    private var usesTrackWidth = false
    /// `GlassPopoverPanel` on macOS 26 and later (stored untyped for the older deployment target).
    private var glassPanelStorage: AnyObject?

    init(state: AppUIState) {
        self.state = state
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configurePopover()
        configureStatusItem()
    }

    /// Lightweight update for playback time without rebuilding the popover.
    func updatePlaybackProgress(track: TrackInfo) {
        state.updateTrackProgress(track)
    }

    /// Repaints the status bar title without rebuilding the popover.
    func updateKaraokeProgress(track: TrackInfo, lyrics: LyricsDocument) {
        updatePlaybackProgress(track: track)
        guard lyrics.isSynced, !lyrics.lines.isEmpty else { return }
        setKaraokeTitle(lyrics: lyrics, track: track)
    }

    func reloadStyle() {
        karaokeTitleView.reloadStyle()
        if usesTrackWidth, let button = statusItem.button {
            statusItem.length = trackItemLength(for: button)
        }
    }

    /// The Liquid Glass panel that replaces the popover on macOS 26 and later, made on first use.
    @available(macOS 26.0, *)
    private var glassPanel: GlassPopoverPanel {
        if let panel = glassPanelStorage as? GlassPopoverPanel {
            return panel
        }
        let state = state
        let panel = GlassPopoverPanel { [weak self] in
            MenuBarPopoverView(state: state) { self?.closePopover() }
        }
        panel.onClose = { [weak self] in
            self?.statusItem.button?.highlight(false)
        }
        glassPanelStorage = panel
        return panel
    }

    private func closePopover() {
        if #available(macOS 26.0, *) {
            (glassPanelStorage as? GlassPopoverPanel)?.dismiss()
        } else {
            popover.performClose(nil)
        }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    /// Content is made on each open and dropped on close, so the SwiftUI graph (lyrics,
    /// timelines) doesn't keep updating while the popover is hidden.
    private func makePopoverContent() -> NSViewController {
        let rootView = MenuBarPopoverView(state: state) { [weak self] in
            self?.closePopover()
        }
        let hostingController = NSHostingController(rootView: rootView)
        if #available(macOS 13.0, *) {
            // Let NSPopover follow the SwiftUI size, so it stays centered when the content changes.
            hostingController.sizingOptions = [.preferredContentSize]
        }
        return hostingController
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            button.title = "♪"
            button.toolTip = "Apple Menubar Lyrics"
            button.font = NSFont.menuBarFont(ofSize: 13)
            button.imagePosition = .imageLeading
            // Song titles can be wider than the fixed track width; end them with "…".
            button.cell?.lineBreakMode = .byTruncatingTail
            button.wantsLayer = true
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            karaokeTitleView.frame = button.bounds
            karaokeTitleView.autoresizingMask = [.width, .height]
            karaokeTitleView.isHidden = true
            button.addSubview(karaokeTitleView)
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if #available(macOS 26.0, *) {
            let panel = glassPanel
            if panel.isShown {
                panel.dismiss()
            } else {
                state.popoverOpenCount += 1
                button.highlight(true)
                panel.show(below: button)
            }
            return
        }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            state.popoverOpenCount += 1
            popover.contentViewController = makePopoverContent()
            // NSPopover centers itself on the item using contentSize, which otherwise still holds
            // the 250×250 default; the SwiftUI view then widens the window to the right only.
            if let contentView = popover.contentViewController?.view {
                let size = contentView.fittingSize
                if size.width > 0, size.height > 0 {
                    popover.contentSize = size
                }
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let window = popover.contentViewController?.view.window {
                window.makeKey()
                window.makeFirstResponder(nil)
            }
        }
    }

    // MARK: - Public updates

    func apply(status: AppStatus) {
        switch status {
        case .idle:
            setTitle("♪", fixedWidth: false)

        case .musicNotRunning:
            setTitle("♪ Music", fixedWidth: false)

        case .stopped:
            setTitle(L("♪ 已停止", "♪ Stopped"), fixedWidth: false)

        case .loadingLyrics(let track):
            setTitle(truncate("… \(track.title)"), fixedWidth: true)

        case .showing(let track, let lyrics, let currentLine):
            if lyrics.isSynced, !lyrics.lines.isEmpty {
                updateKaraokeProgress(track: track, lyrics: lyrics)
            } else {
                let prefix = track.state == .paused ? "⏸ " : ""
                let display = currentLine.isEmpty ? track.displayName : currentLine
                setTitle(truncate(prefix + display), fixedWidth: true)
            }

        case .noLyrics(let track):
            let prefix = track.state == .paused ? "⏸ " : "♪ "
            setTitle(truncate(prefix + track.displayName), fixedWidth: true)

        case .error:
            setTitle(L("♪ 错误", "♪ Error"), fixedWidth: false)
        }
    }

    // MARK: - Helpers

    /// - Parameter fixedWidth: Whether the item keeps the lyrics width. States that belong to a
    ///   track (loading, song title, lyrics) share one width so the item does not jump as playback
    ///   moves between them; states without a track stay compact.
    private func setTitle(_ title: String, fixedWidth: Bool) {
        karaokeTitleView.deactivate()
        karaokeTitleView.isHidden = true
        usesTrackWidth = fixedWidth
        if fixedWidth, let button = statusItem.button {
            statusItem.length = trackItemLength(for: button)
        } else {
            statusItem.length = NSStatusItem.variableLength
        }
        statusItem.button?.title = title
        statusItem.button?.setAccessibilityLabel(nil)
    }

    /// The width used while a track is loaded, whether it shows lyrics or the song title.
    private func trackItemLength(for button: NSStatusBarButton) -> CGFloat {
        if let width = AppPreferences.menuBarLyricsWidth {
            return CGFloat(width)
        }
        let screen = button.window?.screen ?? NSScreen.main
        let screenWidth = screen?.frame.width ?? 1440
        if let rightArea = screen?.auxiliaryTopRightArea, rightArea.width > 0 {
            return min(200, max(160, rightArea.width * 0.25))
        } else if screenWidth <= 1800 {
            return 180
        } else {
            return 200
        }
    }

    private func setKaraokeTitle(lyrics: LyricsDocument, track: TrackInfo) {
        guard let button = statusItem.button else { return }

        let displayText = karaokeTitleView.update(
            lyrics: lyrics,
            track: track,
            placeholder: track.displayName,
            limit: 120
        )
        usesTrackWidth = true
        let length = trackItemLength(for: button)
        if statusItem.length != length {
            statusItem.length = length
        }
        // The lyrics view draws the text; the button only names it for VoiceOver. A (clear)
        // button title would be laid out and drawn again on every frame of the lyrics.
        if !button.title.isEmpty {
            button.title = ""
        }
        if button.accessibilityLabel() != displayText {
            button.setAccessibilityLabel(displayText)
        }
        karaokeTitleView.isHidden = false
    }

    private func truncate(_ text: String, limit: Int = 48) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let end = trimmed.index(trimmed.startIndex, offsetBy: limit - 1)
        return String(trimmed[..<end]) + "…"
    }
}

extension MenuBarController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }
}
