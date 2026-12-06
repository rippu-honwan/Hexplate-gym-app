import HexplateCore
import SwiftUI
import WidgetKit

/// Keeps the widgets current: the snapshot (HexplateCore WidgetData) as widget.json in the App
/// Group the extension reads, written when it changed, and the links a widget tap opens.
@MainActor
enum WidgetSync {
    static let group = "group.com.rippuhonwan.mygym"
    private static var last: Data?

    static func write(_ model: AppModel) {
        guard let history = model.history,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return }
        var snap = WidgetData.snapshot(model.root, history: history, today: model.today, catalog: model.catalog)
        // Supply curated Light and Dark accent hexes from the phone's selected swatch
        // without altering HexplateCore's WidgetData or golden fixtures.
        snap["accent"] = .string(Theme.activeSwatch.lightHex)
        snap["accentDark"] = .string(Theme.activeSwatch.darkHex)
        localize(&snap)
        snap["lang"] = .string(Theme.lproj[Theme.language] ?? "zh-Hant")
        guard let data = try? JSONEncoder().encode(JSONValue.object(snap)), data != last else { return }
        do {
            try data.write(to: dir.appending(path: "widget.json"), options: .atomic)
            last = data
            WidgetCenter.shared.reloadAllTimelines()
        } catch {}
    }

    /// HexplateCore writes the widget's words in English and the widget shows them verbatim, so
    /// the labels, lines and weekday names are put in the app's language here.
    static func localize(_ snap: inout [String: JSONValue]) {
        snap["labels"] = localizedLabels(snap)
        let weekday = Date.FormatStyle(locale: Theme.locale).weekday(.wide)
        func withWeekday(_ v: JSONValue?) -> JSONValue? {
            guard var d = v?.object, let date = d["iso"]?.stringValue.flatMap(Day.date) else { return v }
            d["weekday"] = .string(date.formatted(weekday))
            return .object(d)
        }
        if let days = snap["days"]?.arrayValue { snap["days"] = .array(days.map { withWeekday($0) ?? $0 }) }
        if snap["next"]?.object != nil { snap["next"] = withWeekday(snap["next"]) }
        if var st = snap["streakInfo"]?.object {
            let current = Int(st["current"]?.numberValue ?? 0)
            st["line"] = .string(String(localized: "\(current) week streak"))
            st["bestLine"] = .string(tr("Best: {0}", Int(st["best"]?.numberValue ?? 0)))
            snap["streakInfo"] = .object(st)
        }
        if var w = snap["weight"]?.object {
            let unit = w["unit"]?.stringValue ?? ""
            let line: String = if w["goal"]?.numberValue == nil { String(localized: "No goal set") }
                else if let toGo = w["toGo"]?.numberValue, toGo >= 0.1 { String(localized: "\(Format.number(toGo)) \(unit) to go") }
                else { String(localized: "Goal reached") }
            w["line"] = .string(line)
            snap["weight"] = .object(w)
        }
        if var r = snap["records"]?.object {
            let prs = Int(r["month"]?.numberValue ?? 0)
            r["monthLine"] = .string(prs == 1 ? String(localized: "1 PR this month") : String(localized: "\(prs) PRs this month"))
            snap["records"] = .object(r)
        }
        if var v = snap["volume"]?.object {
            if let pct = v["pct"]?.numberValue.map(Int.init) {
                let change = "\(pct > 0 ? "+" : "")\(pct)%"
                v["line"] = .string(String(localized: "\(change) vs last week"))
            } else {
                v["line"] = .string(String(localized: "Last week: \(v["prevText"]?.stringValue ?? "")"))
            }
            snap["volume"] = .object(v)
        }
    }

    /// HexplateCore writes the labels in English (the keys); the widget shows them verbatim,
    /// so they are translated here in the app's language.
    static func localizedLabels(_ snap: [String: JSONValue]) -> JSONValue {
        var labels = snap["labels"]?.object ?? [:]
        for (k, v) in labels { if let key = v.stringValue { labels[k] = .string(String(localized: String.LocalizationValue(key))) } }
        let weeks = Int(snap["streakInfo"]?.object?["current"]?.numberValue ?? 0)
        labels["streak"] = .string(String(localized: "\(weeks) week streak"))
        return .object(labels)
    }

    /// hexplate:// start?r=a,b, stats, analysis,
    /// weigh-in, home, today, plan, programmes, exercises, gym, nutrition, history, profile.
    static func open(_ url: URL, _ model: AppModel) {
        guard url.scheme == "hexplate" else { return }
        let host = url.host()?.lowercased() ?? ""

        if host == "start" {
            model.pendingCoverWeighIn = false
            model.weighInRequested = false
            if model.active == nil {
                let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "r" }?.value?
                    .split(separator: ",").map(String.init).filter { model.routine($0) != nil } ?? []
                guard !ids.isEmpty else { model.tab = "today"; return }
                model.startWorkout(routineIds: ids)
            }
            model.showWorkout = true
            return
        }

        // Cancel any stale weigh-in request when routing to a new destination.
        model.pendingCoverWeighIn = false
        model.weighInRequested = false

        if host == "weigh-in" {
            model.tab = "profile"
            if model.showWorkout || model.wrappedYear != nil {
                model.pendingCoverWeighIn = true
                model.showWorkout = false
                model.wrappedYear = nil
            } else {
                model.weighInRequested = true
            }
            return
        }

        // Minimise any open full-screen cover so the target tab is visible without ending an active workout.
        if model.showWorkout { model.showWorkout = false }
        if model.wrappedYear != nil { model.wrappedYear = nil }

        switch host {
        case "stats", "analysis":
            model.tab = "analysis"
        case "plan":
            model.gymSegment = .plan
            model.gymResetToken += 1
            model.tab = "gym"
        case "programmes":
            model.gymSegment = .programmes
            model.gymResetToken += 1
            model.tab = "gym"
        case "exercises":
            model.gymSegment = .exercises
            model.gymResetToken += 1
            model.tab = "gym"
        case "gym":
            model.gymResetToken += 1
            model.tab = "gym"
        case "nutrition":
            model.tab = "nutrition"
        case "history", "profile":
            model.tab = "profile"
        default:
            model.tab = "today"
        }
    }
}
