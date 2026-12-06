import SwiftUI
import UIKit

/// Hexplate's "Precision Editorial" color system: warm stone paper in Light, matte carbon in Dark,
/// flat panels framed by hairlines, one accent. `scripts/check_contrast.py` holds every pair to WCAG.
/// Functional status colors keep one meaning each across iPhone and Apple Watch:
///   yellow   a warm-up set
///   purple   a personal record
///   magenta  a superset
///   red      heart rate
/// `destructive` is not the accent: a control that deletes or discards also carries an icon and a label.
enum Theme {
    /// Surface tokens: stone paper in Light, matte carbon and graphite in Dark.
    enum Surface {
        /// Screen backdrop behind lists and scroll views (`#F7F5F0` / `#0A0A0C`).
        static let canvas = Theme.adaptive(light: 0xF7F5F0, dark: 0x0A0A0C)
        /// Panel / list row fill (`#FFFDF9` / `#141417`).
        static let card = Theme.adaptive(light: 0xFFFDF9, dark: 0x141417)
        /// Elevated nested surface (`#FFFDF9` / `#1C1C21`).
        static let elevated = Theme.adaptive(light: 0xFFFDF9, dark: 0x1C1C21)
        /// Inset row / empty heatmap cell fill (`#EFECE4` / `#1C1C21`).
        static let inset = Theme.adaptive(light: 0xEFECE4, dark: 0x1C1C21)
        /// Inactive chart bar fill, >= 3:1 against canvas, card and inset (WCAG 1.4.11).
        static let chartTrack = Theme.adaptive(light: 0x83858D, dark: 0x6C6E77)
        /// High-contrast floating value capsule fill (`#111113` / `#F5F5F7`).
        static let valueCapsule = Theme.adaptive(light: 0x111113, dark: 0xF5F5F7)
        /// Text drawn inside `valueCapsule` (`#FFFFFF` / `#111113`).
        static let valueCapsuleInk = Theme.adaptive(light: 0xFFFFFF, dark: 0x111113)
    }

    /// Text and hairline tokens (text >= 4.8:1 on card, canvas and inset).
    enum Ink {
        static let primary = Theme.adaptive(light: 0x111113, dark: 0xF5F5F7)
        static let secondary = Theme.adaptive(light: 0x5A5C63, dark: 0x9A9CA4)
        static let tertiary = Theme.adaptive(light: 0x64666E, dark: 0x8E9099)
        static let hairline = Theme.adaptiveAlpha(light: 0x000000, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.10)
        static let cardBorder = hairline
        static let cardBorderHighContrast = Theme.adaptiveAlpha(light: 0x000000, lightAlpha: 0.26, dark: 0xFFFFFF, darkAlpha: 0.26)
    }

    /// A curated accent swatch with WCAG-verified Light and Dark shades.
    struct AccentSwatch: Identifiable {
        let id: String
        let name: LocalizedStringResource
        let lightRGB: UInt32
        let darkRGB: UInt32

        /// Dynamic Light/Dark accent color.
        var color: Color { Theme.adaptive(light: lightRGB, dark: darkRGB) }
        /// Static Light shade for paper PDFs and Light-mode widget exports.
        var lightColor: Color { Theme.rgb(lightRGB) }
        /// Static Dark shade for Dark-mode widget and Live Activity exports.
        var darkColor: Color { Theme.rgb(darkRGB) }
        var lightHex: String { Theme.hex(lightRGB) }
        var darkHex: String { Theme.hex(darkRGB) }
    }

    static let warmup = Color(red: 1, green: 0xd6 / 255, blue: 0x0a / 255)
    /// Ink drawn on warm-up yellow pills/chips (always dark for high contrast on yellow).
    static let onWarmup = Color.black
    /// Scheme-adaptive ink drawn on `Theme.accent` controls and badges (white in Light, black in Dark).
    static let ink = adaptive(light: 0xFFFFFF, dark: 0x000000)
    static let record = adaptive(light: 0x8E2FC4, dark: 0xBF5AF2)
    static let superset = adaptive(light: 0xC21A9C, dark: 0xFF4FD8)
    static let heart = Color.red
    /// Deleting, discarding, resetting. Always with an icon and a label, never colour alone.
    static let destructive = adaptive(light: 0xC81E1E, dark: 0xFF453A)

    /// The app's language, picked in Settings -> Units & language: "zh" (Traditional Chinese, the
    /// default), "en" or "ja". Read once at launch; `applyLanguage` makes the bundle follow it next launch.
    static let languageKey = "language"
    static let languages = ["zh", "en", "ja"]
    static let language: String = {
        let saved = UserDefaults.standard.string(forKey: languageKey) ?? "zh"
        return languages.contains(saved) ? saved : "zh"
    }()
    /// The `.lproj` each language loads (English is the keys themselves, in en.lproj).
    static let lproj = ["zh": "zh-Hant", "en": "en", "ja": "ja"]
    /// The language's name in itself, from the system (no literals in code).
    static func endonym(_ lang: String) -> String {
        let id = lproj[lang] ?? lang
        return Locale(identifier: id).localizedString(forIdentifier: id)?.localizedCapitalized ?? lang
    }
    /// Joins short lists: the ideographic comma in Chinese and Japanese, ", " in English.
    static let listSeparator = language == "en" ? ", " : "\u{3001}"
    /// SwiftUI looks every Text up by it, and dates and numbers follow it.
    static let locale = Locale(identifier: ["zh": "zh_Hant_HK", "en": "en_HK", "ja": "ja_JP"][language] ?? "zh_Hant_HK")

    /// The accent (Settings -> Look & Home), per phone and read at launch like the language.
    /// Keeps existing IDs (`teal`..`lime`) for backward compatibility with saved preferences.
    static let accentKey = "accentColor"
    static let accents: [AccentSwatch] = [
        AccentSwatch(id: "teal", name: "Teal", lightRGB: 0x1B6B75, darkRGB: 0x5BBAC6),
        AccentSwatch(id: "sky", name: "Blue", lightRGB: 0x2C5E9E, darkRGB: 0x6FA6EA),
        AccentSwatch(id: "violet", name: "Purple", lightRGB: 0x6E4B9E, darkRGB: 0xB292E0),
        AccentSwatch(id: "pink", name: "Pink", lightRGB: 0xA83B57, darkRGB: 0xE68098),
        AccentSwatch(id: "red", name: "Red", lightRGB: 0xAE332F, darkRGB: 0xE87670),
        AccentSwatch(id: "orange", name: "Orange", lightRGB: 0xA84110, darkRGB: 0xF08C4B),
        AccentSwatch(id: "gold", name: "Yellow", lightRGB: 0x775C11, darkRGB: 0xD4B65E),
        AccentSwatch(id: "lime", name: "Green", lightRGB: 0x286E47, darkRGB: 0x6EC492),
    ]
    /// Burnt copper, for a phone that never picked an accent; a saved pick stays.
    static let defaultAccentId = "orange"
    static let accentId = UserDefaults.standard.string(forKey: accentKey) ?? defaultAccentId
    static let activeSwatch: AccentSwatch = accents.first { $0.id == accentId }
        ?? accents.first { $0.id == defaultAccentId }!

    /// Dynamic Light/Dark accent color; the default resolves through `AccentColor.colorset`,
    /// which holds the same two values.
    static let accent: Color = activeSwatch.id == defaultAccentId ? .accentColor : activeSwatch.color
    /// Static Light-mode accent for white-paper PDF exports regardless of current app Dark Mode.
    static let paperAccent: Color = activeSwatch.lightColor

    static func rgb(_ v: UInt32) -> Color {
        Color(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static func hex(_ v: UInt32) -> String {
        String(format: "#%06X", v & 0xFFFFFF)
    }

    /// The bundle picks the language's .lproj from this, whatever the device's language.
    static func applyLanguage(_ lang: String) {
        UserDefaults.standard.set([lproj[lang] ?? "zh-Hant"], forKey: "AppleLanguages")
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        adaptiveAlpha(light: light, lightAlpha: 1, dark: dark, darkAlpha: 1)
    }

    static func adaptiveAlpha(light: UInt32, lightAlpha: CGFloat, dark: UInt32, darkAlpha: CGFloat) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let v = isDark ? dark : light
            let a = isDark ? darkAlpha : lightAlpha
            return UIColor(
                red: CGFloat(v >> 16 & 0xFF) / 255,
                green: CGFloat(v >> 8 & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255,
                alpha: a
            )
        })
    }
}

extension View {
    /// Dragging the list down hides the keyboard; a tap outside a field does too (KeyboardDismisser),
    /// so the number pad, which has no return key, needs no Done button above it.
    func keyboardDismissal() -> some View {
        scrollDismissesKeyboard(.interactively)
    }
}

/// A tap anywhere outside a text field closes the keyboard, the way people expect: the number pad
/// has no return key. One recogniser per window, which sheets and covers share; it
/// lets every tap through, so the button tapped still works.
@MainActor
final class KeyboardDismisser: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardDismisser()

    static func install() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where !(window.gestureRecognizers ?? []).contains(where: { $0.delegate === shared }) {
                let tap = UITapGestureRecognizer(target: shared, action: #selector(close))
                tap.cancelsTouchesInView = false
                tap.delegate = shared
                window.addGestureRecognizer(tap)
            }
        }
    }

    @objc private func close() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let v = view {
            if v is UITextField || v is UITextView { return false }
            view = v.superview
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
