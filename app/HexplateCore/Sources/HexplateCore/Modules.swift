import Foundation

/// Whole feature areas switched on and off. `modules = {id: bool}` holds
/// only the choices made: a missing key is on. Off hides a module's screens; nothing is deleted.
public enum Modules {
    /// The modules Hexplate has screens for, in display order. The watch is always on and has no
    /// switch.
    public static let ids = ["effort", "plates", "strength", "body", "health", "motivation", "videos", "insights"]

    /// Opt-in modules that stay off when their key is absent from `modules`.
    private static let defaultOff: Set<String> = ["videos", "insights"]

    public static func isOn(_ s: [String: JSONValue], _ id: String) -> Bool {
        if defaultOff.contains(id) {
            return s["modules"]?.object?[id] == .bool(true)
        }
        return s["modules"]?.object?[id] != .bool(false)
    }

    /// `s` with one module switched.
    public static func set(_ s: inout [String: JSONValue], _ id: String, _ on: Bool) {
        var m = s["modules"]?.object ?? [:]
        m[id] = .bool(on)
        s["modules"] = .object(m)
    }
}
