import AppKit
import Foundation

enum AppPreferences {
    private enum Key {
        static let appLanguage = "app.language"
        static let menuBarActiveColor = "menuBarLyrics.activeColor"
        static let menuBarInactiveColor = "menuBarLyrics.inactiveColor"
        static let menuBarSimulateWordTiming = "menuBarLyrics.simulateWordTiming"
        static let exportIncludeTranslation = "export.includeTranslation"
        static let exportIncludeTransliteration = "export.includeTransliteration"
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

    // MARK: - Export

    static var exportIncludeTranslation: Bool {
        get { defaultedBool(Key.exportIncludeTranslation, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.exportIncludeTranslation) }
    }

    static var exportIncludeTransliteration: Bool {
        get { defaultedBool(Key.exportIncludeTransliteration, default: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.exportIncludeTransliteration) }
    }

    static var lyricsExportOptions: LyricsExportOptions {
        LyricsExportOptions(
            includeTranslation: exportIncludeTranslation,
            includeTransliteration: exportIncludeTransliteration
        )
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
