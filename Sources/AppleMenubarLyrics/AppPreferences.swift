import AppKit
import Foundation

/// How the menu bar moves from one lyric line to the next.
enum MenuBarLineTransition: String, CaseIterable, Identifiable {
    case none
    case fade
    case blur
    case slide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return L("无", "None")
        case .fade: return L("淡入淡出", "Fade")
        case .blur: return L("模糊", "Blur")
        case .slide: return L("滑动", "Slide")
        }
    }
}

/// Where the pronunciation goes relative to the lyric.
enum PronunciationPosition: String, CaseIterable, Identifiable {
    case above
    case below

    var id: String { rawValue }

    var title: String {
        switch self {
        case .above: return L("上方", "Above")
        case .below: return L("下方", "Below")
        }
    }
}

enum AppPreferences {
    private enum Key {
        static let appLanguage = "app.language"
        static let menuBarActiveColor = "menuBarLyrics.activeColor"
        static let menuBarInactiveColor = "menuBarLyrics.inactiveColor"
        static let menuBarSimulateWordTiming = "menuBarLyrics.simulateWordTiming"
        static let menuBarWidth = "menuBarLyrics.width"
        static let menuBarTransition = "menuBarLyrics.transition"
        static let menuBarLeadTime = "menuBarLyrics.leadTime"
        static let menuBarShowPronunciation = "menuBarLyrics.showPronunciation"
        static let menuBarPronunciationPosition = "menuBarLyrics.pronunciationPosition"
        static let menuBarAlignPronunciation = "menuBarLyrics.alignPronunciation"
        static let menuBarWordFloat = "menuBarLyrics.wordFloat"
        static let menuBarWordGlow = "menuBarLyrics.wordGlow"
    }

    // MARK: - General

    static var appLanguage: AppLanguage {
        get { enumValue(Key.appLanguage, default: .system) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.appLanguage) }
    }

    // MARK: - Menu bar lyrics

    static let defaultMenuBarLyricsActiveColor = adaptiveLabelColor(alpha: 0.96)
    static let defaultMenuBarLyricsInactiveColor = adaptiveLabelColor(alpha: 0.42)

    /// Black or white text at `alpha`, chosen again for every appearance it is drawn in.
    ///
    /// `NSColor.labelColor.withAlphaComponent(_:)` resolves immediately to a fixed sRGB
    /// color, so a default built that way keeps the appearance active at launch. The
    /// menu bar can be dark while the app itself is light (dark wallpaper), so the
    /// default has to resolve against the status item's own appearance.
    static func adaptiveLabelColor(alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha)
        }
    }

    static var menuBarLyricsActiveColor: NSColor {
        get { color(Key.menuBarActiveColor, default: defaultMenuBarLyricsActiveColor) }
        set { setColor(newValue, forKey: Key.menuBarActiveColor) }
    }

    static var menuBarLyricsInactiveColor: NSColor {
        get { color(Key.menuBarInactiveColor, default: defaultMenuBarLyricsInactiveColor) }
        set { setColor(newValue, forKey: Key.menuBarInactiveColor) }
    }

    static func resetMenuBarLyricsColors() {
        [Key.menuBarActiveColor, Key.menuBarInactiveColor]
            .forEach(UserDefaults.standard.removeObject(forKey:))
    }

    /// Sweep the highlight across lines that only have line-level timing.
    static var menuBarLyricsSimulateWordTiming: Bool {
        get { defaultedBool(Key.menuBarSimulateWordTiming, default: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.menuBarSimulateWordTiming) }
    }

    static let menuBarLyricsWidthRange: ClosedRange<Double> = 120...480

    /// Fixed width of the status item while a track is loaded; `nil` picks one from the screen.
    static var menuBarLyricsWidth: Double? {
        get {
            guard let value = UserDefaults.standard.object(forKey: Key.menuBarWidth) as? NSNumber else {
                return nil
            }
            let width = value.doubleValue
            guard width.isFinite else { return nil }
            return min(menuBarLyricsWidthRange.upperBound, max(menuBarLyricsWidthRange.lowerBound, width))
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: Key.menuBarWidth)
            } else {
                UserDefaults.standard.removeObject(forKey: Key.menuBarWidth)
            }
        }
    }

    static var menuBarLyricsTransition: MenuBarLineTransition {
        get { enumValue(Key.menuBarTransition, default: .blur) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.menuBarTransition) }
    }

    static let menuBarLyricsLeadTimeRange: ClosedRange<Double> = 0...1

    /// How many seconds before a line starts the bar switches to it.
    static var menuBarLyricsLeadTime: Double {
        get {
            guard let value = UserDefaults.standard.object(forKey: Key.menuBarLeadTime) as? NSNumber,
                  value.doubleValue.isFinite else { return 0.25 }
            return min(menuBarLyricsLeadTimeRange.upperBound, max(menuBarLyricsLeadTimeRange.lowerBound, value.doubleValue))
        }
        set { UserDefaults.standard.set(newValue, forKey: Key.menuBarLeadTime) }
    }

    /// Show the pronunciation (transliteration) with the lyric when the song has one.
    static var menuBarLyricsShowPronunciation: Bool {
        get { defaultedBool(Key.menuBarShowPronunciation, default: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.menuBarShowPronunciation) }
    }

    static var menuBarLyricsPronunciationPosition: PronunciationPosition {
        get { enumValue(Key.menuBarPronunciationPosition, default: .above) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.menuBarPronunciationPosition) }
    }

    /// Lay each syllable out over (or under) its character, lighting up with it; otherwise the
    /// pronunciation and the lyric are each laid out (and scrolled) on their own.
    static var menuBarLyricsAlignPronunciation: Bool {
        get { defaultedBool(Key.menuBarAlignPronunciation, default: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.menuBarAlignPronunciation) }
    }

    /// Words rise slightly as they are sung, as in Apple Music.
    static var menuBarLyricsWordFloat: Bool {
        get { defaultedBool(Key.menuBarWordFloat, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.menuBarWordFloat) }
    }

    /// Long held words glow while they are sung.
    static var menuBarLyricsWordGlow: Bool {
        get { defaultedBool(Key.menuBarWordGlow, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.menuBarWordGlow) }
    }

    // MARK: - Storage helpers

    private static func defaultedBool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil
            ? value
            : UserDefaults.standard.bool(forKey: key)
    }

    private static func enumValue<T: RawRepresentable>(
        _ key: String,
        default value: T
    ) -> T where T.RawValue == String {
        guard let rawValue = UserDefaults.standard.string(forKey: key),
              let result = T(rawValue: rawValue) else { return value }
        return result
    }

    private static func color(_ key: String, default defaultColor: NSColor) -> NSColor {
        storedColor(key) ?? defaultColor
    }

    private static func storedColor(_ key: String) -> NSColor? {
        guard let stored = UserDefaults.standard.array(forKey: key), stored.count == 4 else {
            return nil
        }
        let components = stored.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard components.count == 4,
              components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            return nil
        }
        return NSColor(
            srgbRed: CGFloat(components[0]),
            green: CGFloat(components[1]),
            blue: CGFloat(components[2]),
            alpha: CGFloat(components[3])
        )
    }

    private static func setColor(_ color: NSColor, forKey key: String) {
        guard let color = color.usingColorSpace(.sRGB) else { return }
        let components = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
            .map(Double.init)
        guard components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return }
        UserDefaults.standard.set(components, forKey: key)
    }
}
