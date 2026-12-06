import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/*
 * What the Home Screen and Lock Screen widgets and the workout's Live Activity look like.
 * Compiled into the widget extension (HexplateWidgets) and into the app. Text and SF Symbols only: no exercise animations or pictures (Gym visual
 * licence). The words come from the app, in its language.
 */

// MARK: - the snapshot

@available(iOS 17.0, *)
struct WidgetSnapshot: Codable {
    struct Exercise: Codable, Hashable { var name: String; var line: String? }
    struct Day: Codable, Hashable {
        var iso: String
        var weekday: String?
        var name: String?
        var count: Int?
        var exercises: [Exercise]?
        var done: Bool?
        var ids: [String]?
    }
    struct Week: Codable { var done: Int; var planned: Int }
    struct PR: Codable { var name: String; var value: String?; var d: String? }
    struct Active: Codable { var id: String?; var name: String?; var start: Double?; var done: Int; var total: Int }
    struct Labels: Codable {
        var today: String?
        var restDay: String?
        var upNext: String?
        var thisWeek: String?
        var weekStreak: String?
        var streak: String?
        var lastPR: String?
        var done: String?
        var running: String?
        // v 2 (the configurable widget)
        var weightGoal: String?
        var nextWorkout: String?
        var records: String?
        var volume: String?
        var challenges: String?
        var freezes: String?
        var nothingPlanned: String?
        var noWeighIn: String?
        var startNow: String?
    }
    // v 2: one block per thing the configurable widget can show.
    struct StreakInfo: Codable { var current: Int; var best: Int; var freezes: Int; var weekDone: Bool?; var next: Int?; var line: String?; var bestLine: String? }
    struct Weight: Codable { var current: Double; var goal: Double?; var toGo: Double?; var unit: String?; var trend: [Double]?; var currentText: String?; var goalText: String?; var line: String? }
    struct Records: Codable { var month: Int; var monthLine: String?; var last: PR? }
    struct Volume: Codable { var now: Double; var prev: Double; var unit: String?; var pct: Int?; var nowText: String?; var prevText: String?; var line: String? }
    // The monthly challenges: how many of the month's are done.
    struct ChallengeItem: Codable { var id: String; var title: String?; var count: String?; var pct: Int?; var done: Bool? }
    struct Challenges: Codable { var month: String?; var done: Int; var total: Int; var items: [ChallengeItem]?; var line: String?; var next: String? }

    var v: Int
    var today: String
    var weekFrom: String?
    var weekUntil: String?
    var accent: String?
    var accentDark: String?
    /// The app's language (an .lproj name), so the widget follows it, not the device's.
    var lang: String?
    var ink: String?
    var days: [Day]
    var week: Week?
    var streak: Int?
    var lastPR: PR?
    var active: Active?
    var labels: Labels?
    var streakInfo: StreakInfo?
    var weight: Weight?
    var records: Records?
    var volume: Volume?
    var challenges: Challenges?

    static func load() -> WidgetSnapshot? {
        guard let url = HexplateGroup.container?.appendingPathComponent("widget.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}

/// The snapshot as of one moment: the day it is then, the next day with a plan, this week.
@available(iOS 17.0, *)
struct WidgetModel {
    let snap: WidgetSnapshot?
    let date: Date

    static func isoDay(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    var iso: String { WidgetModel.isoDay(date) }
    var locale: Locale { snap?.lang.map { Locale(identifier: $0) } ?? .current }
    var labels: WidgetSnapshot.Labels { snap?.labels ?? WidgetSnapshot.Labels() }
    var day: WidgetSnapshot.Day? { snap?.days.first { $0.iso == iso } }
    var next: WidgetSnapshot.Day? { snap?.days.first { $0.iso > iso && $0.name != nil } }
    /// A workout running now; one from a day gone by is stale (the app ends it when it opens).
    var active: WidgetSnapshot.Active? { snap?.today == iso ? snap?.active : nil }
    var weekDone: Int {
        guard let w = snap?.week else { return 0 }
        if let until = snap?.weekUntil, iso >= until { return 0 }
        return w.done
    }
    var weekPlanned: Int { snap?.week?.planned ?? 0 }
    var streak: Int { snap?.streak ?? 0 }

    /// Curated Light or Dark accent from the phone's selected swatch (falls back to Burnt Copper).
    func accent(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return Color(hex: snap?.accentDark) ?? Color(hex: snap?.accent) ?? WidgetPalette.defaultDarkAccent
        }
        return Color(hex: snap?.accent) ?? WidgetPalette.defaultLightAccent
    }

    /// Scheme-matching ink drawn on top of `accent(for:)` (white in Light, black in Dark).
    func ink(for scheme: ColorScheme) -> Color {
        scheme == .light ? .white : .black
    }
}

/// Color tokens for Home Screen, Lock Screen, and StandBy widgets, mirroring the iPhone app's
/// stone paper in Light and matte carbon in Dark (Theme.Surface and Theme.Ink).
@available(iOS 17.0, *)
enum WidgetPalette {
    static let card = adaptive(light: 0xFFFDF9, dark: 0x141417)
    /// Behind the Live Activity on the Lock Screen.
    static let carbon = Color(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0C / 255)
    static let track = adaptiveAlpha(light: 0x000000, lightAlpha: 0.09, dark: 0xFFFFFF, darkAlpha: 0.14)
    static let divider = adaptiveAlpha(light: 0x000000, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.10)
    static let record = adaptive(light: 0x8E2FC4, dark: 0xBF5AF2)
    static let defaultLightAccent = Color(red: 0xA8 / 255, green: 0x41 / 255, blue: 0x10 / 255)
    static let defaultDarkAccent = Color(red: 0xF0 / 255, green: 0x8C / 255, blue: 0x4B / 255)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        adaptiveAlpha(light: light, lightAlpha: 1, dark: dark, darkAlpha: 1)
    }

    private static func adaptiveAlpha(light: UInt32, lightAlpha: CGFloat, dark: UInt32, darkAlpha: CGFloat) -> Color {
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

@available(iOS 17.0, *)
extension Color {
    init?(hex: String?) {
        guard let hex = hex, hex.count == 7, hex.hasPrefix("#"), let n = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
    }
}

// MARK: - pieces

/// A thin square-ended rail in the accent (drawn by SwiftUI itself, so it also renders into CI's pictures).
@available(iOS 17.0, *)
struct ProgressBar: View {
    let value: Double
    let accent: Color

    var body: some View {
        let clamped = min(1, max(0, value))
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(WidgetPalette.track)
                if clamped > 0 {
                    Rectangle()
                        .fill(accent)
                        .frame(width: max(5, g.size.width * clamped))
                        .widgetAccentable()
                }
            }
        }
        .frame(height: 3)
    }
}

@available(iOS 17.0, *)
struct WeekRing: View {
    let done: Int
    let planned: Int
    let accent: Color
    var size: CGFloat = 56

    var body: some View {
        let frac = planned > 0 ? min(1, Double(done) / Double(planned)) : (done > 0 ? 1 : 0)
        let strokeWidth = max(3, size / 11)
        ZStack {
            Circle().stroke(WidgetPalette.track, lineWidth: strokeWidth)
            Circle().trim(from: 0, to: frac)
                .stroke(accent, lineWidth: strokeWidth)
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
            Text(planned > 0 ? "\(done)/\(planned)" : "\(done)")
                .font(.system(size: size / 4, weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
        }
        .frame(width: size, height: size)
    }
}

/// A hairline between a block's heading and what it says.
@available(iOS 17.0, *)
struct HairRule: View {
    var body: some View {
        Rectangle().fill(WidgetPalette.divider).frame(height: 0.5)
    }
}

@available(iOS 17.0, *)
struct TodayHeader: View {
    @Environment(\.colorScheme) private var scheme
    let model: WidgetModel

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "dumbbell.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(model.accent(for: scheme))
                    .widgetAccentable()
                Text((model.active != nil ? model.labels.running : model.labels.today) ?? "Today")
                    .font(.caption2.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.4)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            HairRule()
        }
    }
}

/// Today in a few lines: the running workout, today's plan, or the rest day and what comes next.
@available(iOS 17.0, *)
struct TodayBlock: View {
    @Environment(\.colorScheme) private var scheme
    let model: WidgetModel
    var big = false

    var body: some View {
        let accent = model.accent(for: scheme)
        VStack(alignment: .leading, spacing: 4) {
            if let a = model.active {
                Text(a.name ?? "")
                    .font(.system(big ? .title2 : .headline).weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if let start = a.start {
                    Text(Date(timeIntervalSince1970: start / 1000), style: .timer)
                        .font(.system(.title3).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .widgetAccentable()
                }
                ProgressBar(value: Double(a.done) / Double(max(1, a.total)), accent: accent)
            } else if let d = model.day, let name = d.name {
                Text(name)
                    .font(.system(big ? .title2 : .title3).weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                if d.done == true {
                    Label(model.labels.done ?? "Done", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .widgetAccentable()
                } else if let n = d.count, n > 0 {
                    Label("\(n)", systemImage: "list.bullet")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(model.labels.restDay ?? "Rest day")
                    .font(.system(big ? .title2 : .title3).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let n = model.next {
                    Text("\(model.labels.upNext ?? "Up next"): \(n.weekday ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(n.name ?? "")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
            }
        }
    }
}

@available(iOS 17.0, *)
struct StreakLine: View {
    let model: WidgetModel
    var body: some View {
        Label {
            Text(model.labels.streak ?? "\(model.streak)").lineLimit(1).minimumScaleFactor(0.7)
        } icon: {
            Image(systemName: "flame.fill").foregroundStyle(.orange).widgetAccentable()
        }
        .font(.caption.weight(.semibold))
    }
}

// MARK: - the widgets

/// Placeholder before the app wrote anything.
@available(iOS 17.0, *)
struct WidgetEmpty: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "dumbbell.fill").font(.title3).foregroundStyle(.secondary)
            Text("Open Hexplate once to see your plan here.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@available(iOS 17.0, *)
struct SmallWidgetView: View {
    let model: WidgetModel
    var body: some View {
        if model.snap == nil { WidgetEmpty() } else {
            VStack(alignment: .leading, spacing: 0) {
                TodayHeader(model: model)
                Spacer(minLength: 4)
                TodayBlock(model: model)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

@available(iOS 17.0, *)
struct MediumWidgetView: View {
    @Environment(\.colorScheme) private var scheme
    let model: WidgetModel
    var body: some View {
        if model.snap == nil { WidgetEmpty() } else {
            HStack(alignment: .top, spacing: 12) {
                SmallWidgetView(model: model)
                Rectangle()
                    .fill(WidgetPalette.divider)
                    .frame(width: 0.5)
                    .padding(.vertical, 2)
                VStack(spacing: 8) {
                    Text(model.labels.thisWeek ?? "This week")
                        .font(.caption2.weight(.semibold))
                        .textCase(.uppercase)
                        .kerning(0.4)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    WeekRing(done: model.weekDone, planned: model.weekPlanned, accent: model.accent(for: scheme))
                    StreakLine(model: model)
                }
                .frame(width: 108)
            }
        }
    }
}

@available(iOS 17.0, *)
struct LargeWidgetView: View {
    @Environment(\.colorScheme) private var scheme
    let model: WidgetModel
    var body: some View {
        if model.snap == nil { WidgetEmpty() } else {
            let accent = model.accent(for: scheme)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        TodayHeader(model: model)
                        TodayBlock(model: model, big: true)
                    }
                    Spacer(minLength: 8)
                    WeekRing(done: model.weekDone, planned: model.weekPlanned, accent: accent, size: 50)
                }
                if model.active == nil, let list = model.day?.exercises, !list.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(list.enumerated()), id: \.offset) { _, ex in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(accent)
                                    .frame(width: 5, height: 5)
                                    .widgetAccentable()
                                Text(ex.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text(ex.line ?? "")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                HairRule()
                HStack(alignment: .center) {
                    StreakLine(model: model)
                    Spacer(minLength: 8)
                    if let pr = model.snap?.lastPR {
                        Label {
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(model.labels.lastPR ?? "Last PR").font(.caption2).foregroundStyle(.secondary)
                                Text([pr.name, pr.value ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption.weight(.semibold)).lineLimit(1)
                            }
                        } icon: {
                            Image(systemName: "trophy.fill").foregroundStyle(WidgetPalette.record).widgetAccentable()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Lock Screen, round: the streak.
@available(iOS 17.0, *)
struct StreakCircleView: View {
    let model: WidgetModel
    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: -1) {
                Image(systemName: "flame.fill").font(.system(size: 13, weight: .semibold)).widgetAccentable()
                Text("\(model.streak)")
                    .font(.system(size: 22, weight: .semibold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
            }
        }
        .accessibilityLabel(model.labels.streak ?? "\(model.streak)")
    }
}

/// Lock Screen, wide: the next workout (or the one running).
@available(iOS 17.0, *)
struct NextRectView: View {
    let model: WidgetModel
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let a = model.active {
                Text(model.labels.running ?? "").font(.caption.weight(.semibold)).widgetAccentable().lineLimit(1)
                Text(a.name ?? "").font(.headline).lineLimit(1)
                if let start = a.start { Text(Date(timeIntervalSince1970: start / 1000), style: .timer).font(.caption).monospacedDigit() }
            } else if let d = model.day, let name = d.name, d.done != true {
                Label(model.labels.today ?? "Today", systemImage: "dumbbell.fill").font(.caption.weight(.semibold)).widgetAccentable().lineLimit(1)
                Text(name).font(.headline).lineLimit(2)
            } else if let n = model.next {
                Label("\(model.labels.upNext ?? "Up next") · \(n.weekday ?? "")", systemImage: "calendar").font(.caption.weight(.semibold)).widgetAccentable().lineLimit(1)
                Text(n.name ?? "").font(.headline).lineLimit(2)
            } else {
                Label(model.labels.restDay ?? "Rest day", systemImage: "moon.zzz.fill").font(.headline).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(iOS 17.0, *)
struct NextInlineView: View {
    let model: WidgetModel
    var body: some View {
        if let a = model.active {
            Label(a.name ?? "", systemImage: "dumbbell.fill")
        } else if let d = model.day, let name = d.name, d.done != true {
            Label("\(model.labels.today ?? "Today"): \(name)", systemImage: "dumbbell.fill")
        } else if let n = model.next {
            Label("\(n.weekday ?? ""): \(n.name ?? "")", systemImage: "calendar")
        } else {
            Label(model.labels.restDay ?? "Rest day", systemImage: "moon.zzz.fill")
        }
    }
}

// MARK: - the configurable widget (HexplateWidgets.swift)

/// What the configurable widget can show. The menu's words are in HexplateWidgets.swift (AppEnum).
enum GymWidgetKind: String, CaseIterable, Codable {
    case streak, weight, week, next, records, volume, challenges
}

/// The links a tap opens (WidgetSync.open reads them).
enum GymLink {
    static let home = URL(string: "hexplate://home")!
    static let stats = URL(string: "hexplate://stats")!
    static let weighIn = URL(string: "hexplate://weigh-in")!
    /// The workout already running (a start with no routines goes back to it).
    static let workout = URL(string: "hexplate://start")!
    static func start(_ ids: [String]?) -> URL {
        let ok = (ids ?? []).filter { $0.range(of: "^[A-Za-z0-9_.:-]{1,64}$", options: .regularExpression) != nil }.prefix(8)
        if ok.isEmpty { return home }
        return URL(string: "hexplate://start?r=" + ok.joined(separator: ",")) ?? home
    }
}

/// One block of the configurable widget, as words: what it is, the number, one line, where a tap goes.
@available(iOS 17.0, *)
struct KindContent {
    let kind: GymWidgetKind
    let symbol: String
    let title: String
    let value: String
    /// What the round Lock Screen widget has room for.
    let short: String
    let caption: String
    let url: URL
    var trend: [Double] = []
    var freezes = 0
}

@available(iOS 17.0, *)
extension WidgetModel {
    /// The next workout: today's while it is not done, else the next day with a plan.
    var nextWorkout: WidgetSnapshot.Day? {
        if active == nil, let d = day, d.name != nil, d.done != true { return d }
        return next
    }

    func content(_ kind: GymWidgetKind) -> KindContent {
        let l = labels
        switch kind {
        case .streak:
            let s = snap?.streakInfo
            let n = s?.current ?? streak
            return KindContent(kind: kind, symbol: "flame.fill", title: l.weekStreak ?? "Week streak", value: "\(n)", short: "\(n)",
                               caption: s?.bestLine ?? "", url: GymLink.stats, freezes: s?.freezes ?? 0)
        case .weight:
            let title = l.weightGoal ?? "Weight goal"
            guard let w = snap?.weight else {
                return KindContent(kind: kind, symbol: "scalemass.fill", title: title, value: "–", short: "–", caption: l.noWeighIn ?? "", url: GymLink.weighIn)
            }
            let short = w.toGo.map { String(format: $0 < 10 ? "%.1f" : "%.0f", $0) } ?? String(format: "%.0f", w.current)
            return KindContent(kind: kind, symbol: "scalemass.fill", title: title, value: w.currentText ?? "", short: short,
                               caption: w.line ?? "", url: GymLink.weighIn, trend: w.trend ?? [])
        case .week:
            let v = weekPlanned > 0 ? "\(weekDone)/\(weekPlanned)" : "\(weekDone)"
            return KindContent(kind: kind, symbol: "calendar", title: l.thisWeek ?? "This week", value: v, short: v,
                               caption: snap?.streakInfo?.line ?? l.streak ?? "", url: GymLink.home)
        case .next:
            let title = l.nextWorkout ?? "Next workout"
            if let a = active {
                return KindContent(kind: kind, symbol: "dumbbell.fill", title: l.running ?? title, value: a.name ?? "", short: "\(a.done)/\(a.total)",
                                   caption: "\(a.done)/\(a.total)", url: GymLink.workout)
            }
            guard let d = nextWorkout, let name = d.name else {
                return KindContent(kind: kind, symbol: "dumbbell.fill", title: title, value: l.nothingPlanned ?? "", short: "–", caption: l.restDay ?? "", url: GymLink.home)
            }
            let when = d.iso == iso ? (l.today ?? "Today") : (d.weekday ?? "")
            return KindContent(kind: kind, symbol: "dumbbell.fill", title: title, value: name, short: String(when.prefix(3)),
                               caption: when, url: GymLink.start(d.ids))
        case .records:
            let r = snap?.records
            var caption = r?.monthLine ?? ""
            if let pr = r?.last ?? snap?.lastPR { caption = [pr.name, pr.value ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }
            let n = r?.month ?? 0
            return KindContent(kind: kind, symbol: "trophy.fill", title: l.records ?? "Records", value: "\(n)", short: "\(n)", caption: caption, url: GymLink.stats)
        case .volume:
            let v = snap?.volume
            let short = v?.pct.map { ($0 > 0 ? "+" : "") + "\($0)%" } ?? (v?.nowText ?? "0")
            return KindContent(kind: kind, symbol: "chart.bar.fill", title: l.volume ?? "Volume", value: v?.nowText ?? "0", short: short,
                               caption: v?.line ?? "", url: GymLink.stats)
        case .challenges:
            let c = snap?.challenges
            let v = c.map { "\($0.done)/\($0.total)" } ?? "–"
            return KindContent(kind: kind, symbol: "rosette", title: l.challenges ?? "Challenges", value: v, short: v,
                               caption: c?.next ?? c?.line ?? "", url: GymLink.home)
        }
    }
}

/// The weight goal's last weigh-ins as a thin line.
@available(iOS 17.0, *)
struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { g in
            let lo = values.min() ?? 0, hi = values.max() ?? 1
            let span = max(hi - lo, 0.5), mid = (hi + lo) / 2
            let pts = values.enumerated().map { i, v in
                CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(1, values.count - 1)),
                        y: g.size.height * CGFloat(1 - ((v - mid) / span + 0.5)))
            }
            ZStack {
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    for q in pts.dropFirst() { p.addLine(to: q) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .widgetAccentable()
                if let last = pts.last {
                    Circle().fill(color).frame(width: 5, height: 5).position(last).widgetAccentable()
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Snowflakes for the freezes banked.
@available(iOS 17.0, *)
struct FreezeFlakes: View {
    let n: Int
    var body: some View {
        if n > 0 {
            HStack(spacing: 1) {
                ForEach(0..<min(2, n), id: \.self) { _ in Image(systemName: "snowflake") }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.cyan)
            .widgetAccentable()
        }
    }
}

/// One block: what it is, the number big, one line under it.
@available(iOS 17.0, *)
struct KindBlock: View {
    @Environment(\.colorScheme) private var scheme
    let model: WidgetModel
    let c: KindContent

    var body: some View {
        let accent = model.accent(for: scheme)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: c.symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(c.kind == .streak ? Color.orange : accent)
                    .widgetAccentable()
                Text(c.title)
                    .font(.caption2.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.4)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            HairRule().padding(.top, 2)
            Spacer(minLength: 2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(c.value)
                    .font(c.kind == .next ? .system(.title3).weight(.semibold) : .system(size: 32, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(c.kind == .next ? 2 : 1)
                    .minimumScaleFactor(0.5)
                FreezeFlakes(n: c.freezes)
            }
            if c.trend.count >= 2 { Sparkline(values: c.trend, color: accent).frame(height: 20) }
            if !c.caption.isEmpty {
                Text(c.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The configurable widget in every size it comes in.
@available(iOS 17.0, *)
struct KindWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let model: WidgetModel
    let kind: GymWidgetKind
    let second: GymWidgetKind

    var body: some View {
        let c = model.content(kind)
        Group {
            if model.snap == nil && family != .accessoryInline && family != .accessoryCircular && family != .accessoryRectangular {
                WidgetEmpty()
            } else {
                switch family {
                case .systemMedium:
                    HStack(spacing: 12) {
                        Link(destination: c.url) { KindBlock(model: model, c: c) }
                        Rectangle()
                            .fill(WidgetPalette.divider)
                            .frame(width: 0.5)
                            .padding(.vertical, 2)
                        let d = model.content(second)
                        Link(destination: d.url) { KindBlock(model: model, c: d) }
                    }
                case .accessoryCircular: KindCircleView(c: c)
                case .accessoryRectangular: KindRectView(c: c)
                case .accessoryInline: Label("\(c.title): \(c.value)", systemImage: c.symbol)
                default: KindBlock(model: model, c: c)
                }
            }
        }
        .widgetURL(c.url)
    }
}

@available(iOS 17.0, *)
struct KindCircleView: View {
    let c: KindContent
    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: -1) {
                Image(systemName: c.symbol).font(.system(size: 12, weight: .semibold)).widgetAccentable()
                Text(c.short)
                    .font(.system(size: 19, weight: .semibold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.4)
                    .lineLimit(1)
            }
            .padding(4)
        }
        .accessibilityLabel("\(c.title): \(c.value)")
    }
}

@available(iOS 17.0, *)
struct KindRectView: View {
    let c: KindContent
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(c.title, systemImage: c.symbol).font(.caption.weight(.semibold)).widgetAccentable().lineLimit(1)
            HStack(spacing: 4) {
                Text(c.value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                if c.freezes > 0 { Image(systemName: "snowflake").font(.caption2).widgetAccentable() }
            }
            if !c.caption.isEmpty { Text(c.caption).font(.caption).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

