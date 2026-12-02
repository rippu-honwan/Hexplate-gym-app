import SwiftUI
import UIKit

/// Hexplate's quiet-luxury color system: OLED-first Dark Mode, alabaster Light Mode,
/// WCAG-verified neutral ink hierarchy, and curated desaturated accent swatches.
/// Functional status colors keep one meaning each across iPhone and Apple Watch:
///   yellow   a warm-up set
///   purple   a personal record
///   magenta  a superset
///   red      heart rate
enum Theme {
    /// Quiet-luxury surface tokens: SnowUI alabaster in Light, OLED pure black + graphite in Dark.
    enum Surface {
        /// Screen backdrop behind bento lists and scroll views (`#F5F5F6` / `#000000`).
        static let canvas = Theme.adaptive(light: 0xF5F5F6, dark: 0x000000)
        /// Primary content card / list row fill (`#FFFFFF` / `#161618`).
        static let card = Theme.adaptive(light: 0xFFFFFF, dark: 0x161618)
        /// Elevated nested surface (`#FFFFFF` / `#1C1C1E`).
        static let elevated = Theme.adaptive(light: 0xFFFFFF, dark: 0x1C1C1E)
        /// Inset row / empty heatmap cell fill (`#F0F1F3` / `#222226`).
        static let inset = Theme.adaptive(light: 0xF0F1F3, dark: 0x222226)
        /// Inactive chart bar fill, calibrated to pass WCAG 1.4.11 >= 3:1 against `card` (`#8A8C94` 3.35:1 / `#6C6E77` 3.56:1).
        static let chartTrack = Theme.adaptive(light: 0x8A8C94, dark: 0x6C6E77)
        /// High-contrast floating value capsule fill (`#111113` / `#F5F5F7`).
        static let valueCapsule = Theme.adaptive(light: 0x111113, dark: 0xF5F5F7)
        /// Text drawn inside `valueCapsule` (`#FFFFFF` / `#111113`).
        static let valueCapsuleInk = Theme.adaptive(light: 0xFFFFFF, dark: 0x111113)
        /// Static obsidian graphite base for neutral KPI hero tiles (white text >= 12.1:1 across sheen).
        static let neutralHero = Theme.rgb(0x1E1F23)
    }

    /// Quiet-luxury typography and hairline ink tokens (all >= 5.0:1 on card/canvas/inset).
    enum Ink {
        static let primary = Theme.adaptive(light: 0x111113, dark: 0xF5F5F7)
        static let secondary = Theme.adaptive(light: 0x5A5C63, dark: 0x9A9CA4)
        static let tertiary = Theme.adaptive(light: 0x64666E, dark: 0x8E9099)
        static let hairline = Theme.adaptiveAlpha(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.10)
        static let cardBorder = Theme.adaptiveAlpha(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.07)
        static let cardBorderHighContrast = Theme.adaptiveAlpha(light: 0x000000, lightAlpha: 0.24, dark: 0xFFFFFF, darkAlpha: 0.22)
    }

    /// A curated accent swatch with WCAG-verified Light, Dark, and Hero KPI surface shades.
    struct AccentSwatch: Identifiable {
        let id: String
        let name: LocalizedStringResource
        let lightRGB: UInt32
        let darkRGB: UInt32
        let heroLightRGB: UInt32
        let heroDarkRGB: UInt32

        /// Dynamic Light/Dark accent color.
        var color: Color { Theme.adaptive(light: lightRGB, dark: darkRGB) }
        /// Dynamic Light/Dark hero tile surface calibrated for white text >= 4.85:1 across sheen.
        var heroColor: Color { Theme.adaptive(light: heroLightRGB, dark: heroDarkRGB) }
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

    /// The app's language, picked in Settings -> Units & language: "zh" (Traditional Chinese, the
    /// default) or "en". Read once at launch; `applyLanguage` makes the bundle follow it next launch.
    static let languageKey = "language"
    static let language = UserDefaults.standard.string(forKey: languageKey) == "en" ? "en" : "zh"
    /// SwiftUI looks every Text up by it, and dates and numbers follow it.
    static let locale = Locale(identifier: language == "en" ? "en_HK" : "zh_Hant_HK")

    /// The accent (Settings -> Look & Home), per phone and read at launch like the language.
    /// Keeps existing IDs (`teal`..`lime`) for backward compatibility with saved preferences.
    static let accentKey = "accentColor"
    static let accents: [AccentSwatch] = [
        AccentSwatch(id: "teal", name: "Teal", lightRGB: 0x1B6B75, darkRGB: 0x5BBAC6, heroLightRGB: 0x1B6B75, heroDarkRGB: 0x265E66),
        AccentSwatch(id: "sky", name: "Blue", lightRGB: 0x2C5E9E, darkRGB: 0x6FA6EA, heroLightRGB: 0x2C5E9E, heroDarkRGB: 0x284E80),
        AccentSwatch(id: "violet", name: "Purple", lightRGB: 0x6E4B9E, darkRGB: 0xB292E0, heroLightRGB: 0x6E4B9E, heroDarkRGB: 0x553B7D),
        AccentSwatch(id: "pink", name: "Pink", lightRGB: 0xA83B57, darkRGB: 0xE68098, heroLightRGB: 0xA83B57, heroDarkRGB: 0x852F46),
        AccentSwatch(id: "red", name: "Red", lightRGB: 0xB53632, darkRGB: 0xE87670, heroLightRGB: 0xB53632, heroDarkRGB: 0x8C2C29),
        AccentSwatch(id: "orange", name: "Orange", lightRGB: 0x9E5216, darkRGB: 0xE09A5E, heroLightRGB: 0x9E5216, heroDarkRGB: 0x7D4214),
        AccentSwatch(id: "gold", name: "Yellow", lightRGB: 0x7A5F12, darkRGB: 0xD4B65E, heroLightRGB: 0x7A5F12, heroDarkRGB: 0x665010),
        AccentSwatch(id: "lime", name: "Green", lightRGB: 0x286E47, darkRGB: 0x6EC492, heroLightRGB: 0x286E47, heroDarkRGB: 0x235C3C),
    ]
    static let accentId = UserDefaults.standard.string(forKey: accentKey) ?? "teal"
    static let activeSwatch: AccentSwatch = accents.first { $0.id == accentId } ?? accents[0]

    /// Dynamic Light/Dark accent color; default `"teal"` resolves through `AccentColor.colorset`.
    static let accent: Color = activeSwatch.id == "teal" ? .accentColor : activeSwatch.color
    /// Dynamic Light/Dark hero KPI tile fill for `.accent` sheen cards (white ink >= 4.85:1).
    static let heroAccent: Color = activeSwatch.heroColor
    /// Static Light-mode accent for white-paper PDF exports regardless of current app Dark Mode.
    static let paperAccent: Color = activeSwatch.lightColor

    static func rgb(_ v: UInt32) -> Color {
        Color(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static func hex(_ v: UInt32) -> String {
        String(format: "#%06X", v & 0xFFFFFF)
    }

    /// The bundle picks zh-Hant.lproj or en.lproj (the English keys) from this, whatever the device's language.
    static func applyLanguage(_ lang: String) {
        UserDefaults.standard.set([lang == "en" ? "en" : "zh-Hant"], forKey: "AppleLanguages")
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
