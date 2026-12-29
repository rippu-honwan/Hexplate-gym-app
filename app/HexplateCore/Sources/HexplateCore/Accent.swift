/// The accent colour each client shows, kept in the synced document so the phone and the web
/// can both change it.
///
/// `accent` is the shared pick (and the phone's own when picks are split). `accentSplit: true`
/// lets the watch and the web take `accentWatch` / `accentWeb` instead, each falling back to
/// `accent`. A document without `accentSplit` has not been set up by a phone yet: every client
/// shows the default until the phone copies its own pick in (`adopting`).
public enum Accent {
    public typealias Object = [String: JSONValue]

    /// A swatch: its WCAG-checked Light and Dark shades. Ink on the accent is white in Light, black in Dark.
    public struct Swatch: Equatable, Sendable {
        public let id: String
        public let light: UInt32
        public let dark: UInt32
    }

    /// Keep in step with `dashboard/src/lib/accent.ts`.
    public static let swatches: [Swatch] = [
        Swatch(id: "teal", light: 0x1B6B75, dark: 0x5BBAC6),
        Swatch(id: "sky", light: 0x2C5E9E, dark: 0x6FA6EA),
        Swatch(id: "violet", light: 0x6E4B9E, dark: 0xB292E0),
        Swatch(id: "pink", light: 0xA83B57, dark: 0xE68098),
        Swatch(id: "red", light: 0xAE332F, dark: 0xE87670),
        Swatch(id: "orange", light: 0xA84110, dark: 0xF08C4B),
        Swatch(id: "gold", light: 0x775C11, dark: 0xD4B65E),
        Swatch(id: "lime", light: 0x286E47, dark: 0x6EC492),
    ]
    public static let defaultId = "orange"

    public enum Client: String, Sendable { case phone, watch, web }

    public static func swatch(_ id: String) -> Swatch {
        swatches.first { $0.id == id } ?? swatches.first { $0.id == defaultId }!
    }

    static func known(_ v: JSONValue?) -> String? {
        v?.stringValue.flatMap { id in swatches.contains { $0.id == id } ? id : nil }
    }

    /// Whether a phone has set the document's accent up.
    public static func isSetUp(_ s: Object) -> Bool { if case .bool? = s["accentSplit"] { true } else { false } }
    public static func isSplit(_ s: Object) -> Bool { s["accentSplit"] == .bool(true) }

    /// The accent `client` shows.
    public static func id(_ s: Object, for client: Client) -> String {
        guard isSetUp(s) else { return defaultId }
        let shared = known(s["accent"]) ?? defaultId
        guard isSplit(s) else { return shared }
        switch client {
        case .phone: return shared
        case .watch: return known(s["accentWatch"]) ?? shared
        case .web: return known(s["accentWeb"]) ?? shared
        }
    }

    /// The document key a client's own pick lives in.
    public static func key(for client: Client, split: Bool) -> String {
        guard split else { return "accent" }
        switch client {
        case .phone: return "accent"
        case .watch: return "accentWatch"
        case .web: return "accentWeb"
        }
    }

    /// A document not set up yet takes the phone's own pick as the shared one; nil when nothing changes.
    public static func adopting(_ s: Object, phonePick: String) -> Object? {
        guard !isSetUp(s) else { return nil }
        var out = s
        out["accent"] = .string(known(.string(phonePick)) ?? defaultId)
        out["accentSplit"] = .bool(false)
        return out
    }

    public static func hex(_ v: UInt32) -> String {
        let h = String(v, radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: max(0, 6 - h.count)) + h
    }
}
