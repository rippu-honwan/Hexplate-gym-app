import HexplateCore
import SwiftUI

// The workout as a list of today's exercises, each opening a card:
// a banner over both shows how far the session is; the list's header what it moved and trains; a card holds the exercise
// itself, its numbers today and its record so far, and swiping across cards moves between
// exercises, taking the watch's next set along.

// MARK: - The banner

/// Pinned over the list and over every card: time so far, sets done with a rail of them, and what
/// the watch is doing. There is no heart rate to show: the watch sends calories only.
struct WorkoutBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let p = ExerciseRecords.progress(model.activeEntries)
        let percent = p.total > 0 ? "\(Int((Double(p.done) / Double(p.total) * 100).rounded()))%" : "–"
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if let start = model.active?["start"]?.numberValue, !model.isPastSession {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        HStack(spacing: 5) {
                            Image(systemName: "timer")
                                .foregroundStyle(Theme.Ink.secondary)
                                .accessibilityHidden(true)
                            Text(verbatim: Format.seconds(Date.now.timeIntervalSince1970 - start / 1000))
                        }
                        .font(.system(.headline, design: .rounded))
                        .accessibilityElement(children: .combine)
                    }
                }
                Spacer(minLength: 4)
                if !model.isPastSession && WatchStartBar.watchReady { watch }
                Text(verbatim: "\(p.done) / \(p.total) · \(percent)")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .accessibilityHidden(true)
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                .tint(Theme.accent)
                .accessibilityLabel("Sets done")
                .accessibilityValue(tr("{0} of {1}", p.done, p.total))
        }
        .foregroundStyle(Theme.Ink.primary)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        // A bar, like the system's own: it stops growing before it takes over the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// The watch glyph, a dot while it records, and its active calories once it sends them.
    private var watch: some View {
        let recording = model.watchRecording.map { model.now - $0.at < 15 * 60_000 } ?? false
        let kcal = model.watchKcal.flatMap { $0.wid == model.active?["id"]?.stringValue ? "\(Int($0.kcal)) kcal" : nil }
        return HStack(spacing: 4) {
            if recording { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
            Image(systemName: "applewatch")
            if let kcal { Text(verbatim: kcal) }
        }
        .font(.system(.caption, design: .rounded).weight(.semibold))
        .foregroundStyle(Theme.Ink.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(recording ? "Recording on the watch" : "Apple Watch")
        .accessibilityValue(kcal ?? "")
    }
}

// MARK: - The list's header

/// What the session moved and burned, and which muscles it trains, darker for more of today's sets.
struct WorkoutHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = model.activeEntries
        let volume = entries.reduce(0) { $0 + ExerciseRecords.metrics([$1]).session }
        let levels = ExerciseRecords.sessionMuscles(entries, catalog: model.catalog)

        VStack(spacing: DesignTokens.kpiGap) {
            TelemetryStrip {
                LedgerMetricCell(title: "Lifted", value: "\(Format.number(volume)) \(model.settings.unit)")
                LedgerMetricCell(title: "Calories", value: calories)
            }
            EditorialPanel {
                bodyMaps(levels: levels)
                    .frame(maxWidth: .infinity)
                    .frame(height: 144)
            }
        }
    }

    private func bodyMaps(levels: [String: Double]) -> some View {
        HStack(spacing: 2) {
            BodyMap(side: .front, levels: levels, female: model.root["body"] == .string("female"))
            BodyMap(side: .back, levels: levels, female: model.root["body"] == .string("female"))
        }
        .accessibilityElement()
        .accessibilityLabel(muscleSummary(levels))
    }

    /// The watch's active calories when it sends them; else an estimate from the time so far and
    /// your weight. ponytail: MET 5 for weight training, about what Apple Health counts for it.
    private var calories: String {
        if let k = model.watchKcal, k.wid == model.active?["id"]?.stringValue { return "\(Int(k.kcal)) kcal" }
        guard let start = model.active?["start"]?.numberValue, !model.isPastSession else { return "–" }
        let kg = BodyData.weights(model.root).last.map { model.settings.unit == "lb" ? $0.weight * 0.4536 : $0.weight } ?? 70
        let hours = max(0, Date.now.timeIntervalSince1970 - start / 1000) / 3600
        return "≈ \(Int((5 * kg * hours).rounded())) kcal"
    }

    private func muscleSummary(_ levels: [String: Double]) -> String {
        let names = levels.sorted { $0.value > $1.value }.prefix(4).map { model.catalog.muscleName($0.key) }
        return names.isEmpty ? String(localized: "No muscles yet") : tr("Trains most: {0}", names.joined(separator: ", "))
    }
}

// MARK: - A row of the list

/// One exercise of today in the workout list: its picture, name and plan, how many sets are done, and its ⋯ menu.
/// Tapping the row opens its card.
struct WorkoutEntryRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let index: Int
    let entry: AppModel.Object
    let open: () -> Void
    let onAction: (EntryAction) -> Void

    var body: some View {
        let id = entry["id"]?.stringValue ?? ""
        let work = (entry["sets"]?.arrayValue ?? []).filter { !Session.isWarmup($0) }
        let done = work.filter(Session.hasCompletedWork).count
        // Large text: picture, name and count stack, so the name keeps the row's width.
        let stacked = typeSize.isAccessibilitySize
        let label = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 10) {
            Button(action: open) {
                label {
                    ExerciseThumb(id: id)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.catalog[id]?.displayName ?? id)
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.Ink.primary)
                            .lineLimit(stacked ? nil : 2)
                        // One line when it fits; else the badges above the plan, so neither is cut.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                badges
                                planText(work).fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) { badges }
                                planText(work)
                            }
                        }
                    }
                    if !stacked { Spacer(minLength: 4) }
                    if !work.isEmpty && done == work.count {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.tint)
                            .accessibilityLabel("All sets done")
                    } else if done > 0 {
                        StatusPill(verbatim: "\(done)/\(work.count)", color: Theme.Ink.secondary)
                    }
                }
                .frame(maxWidth: stacked ? .infinity : nil, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the exercise"))
            EntryMenu(index: index, entry: entry, onAction: onAction)
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.Ink.secondary)
        }
    }

    @ViewBuilder private var badges: some View {
        if let sg = entry["sg"]?.stringValue, !sg.isEmpty {
            StatusPill(text: "Superset", color: Theme.superset)
        }
        if model.isRecord(entry) { StatusPill(text: "PR", color: Theme.record) }
    }

    private func planText(_ work: [JSONValue]) -> some View {
        Text(verbatim: plan(work))
            .font(.subheadline)
            .foregroundStyle(Theme.Ink.secondary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
    }

    /// "3 sets · 60 kg × 8", "3 sets · 45 s", from the next set still to do (else the last).
    private func plan(_ work: [JSONValue]) -> String {
        guard let row = (work.first { !Session.hasCompletedWork($0) } ?? work.last)?.object else { return "" }
        let id = entry["id"]?.stringValue ?? ""
        let storedUnit = model.settings.unit
        let displayUnit = Session.exerciseUnit(model.root, id)
        let sets = tr(work.count == 1 ? "{0} set" : "{0} sets", work.count)
        let w = Session.weightToDisplay(row["w"]?.numberValue ?? 0, storedUnit: storedUnit, displayUnit: displayUnit)
        let r = row["r"]?.numberValue ?? 0
        if let sec = row["sec"]?.numberValue, sec > 0 { return "\(sets) · \(Int(sec)) s" }
        if let min = row["min"]?.numberValue, min > 0 { return "\(sets) · \(Format.number(min)) min" }
        return w > 0 ? "\(sets) · \(Format.number(w)) \(displayUnit) × \(Int(r))" : r > 0 ? "\(sets) · × \(Int(r))" : sets
    }
}

// MARK: - The cards

/// The exercise cards, one per entry, swiped across like pages; the watch's next set follows the
/// card on screen.
struct ExerciseCards: View {
    @Environment(AppModel.self) private var model
    @Environment(RestTimer.self) private var timer
    @Namespace private var bottomBar
    @State private var index: Int
    let onAction: (EntryAction) -> Void

    init(start: Int, onAction: @escaping (EntryAction) -> Void) {
        _index = State(initialValue: start)
        self.onAction = onAction
    }

    var body: some View {
        let entries = model.activeEntries
        TabView(selection: $index) {
            ForEach(entries.indices, id: \.self) { i in
                ExerciseCard(index: i, entry: entries[i], next: supersetNext(after: i, in: entries), onAction: onAction)
                    .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Theme.Surface.canvas)
        .safeAreaBar(edge: .top) { WorkoutBanner() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(verbatim: entries.indices.contains(index) ? (entries[index]["id"]?.stringValue).map { model.catalog[$0]?.displayName ?? $0 } ?? "" : "")
                        .font(.headline)
                        .foregroundStyle(Theme.Ink.primary)
                        .lineLimit(1)
                    Text(tr("{0} of {1}", index + 1, entries.count))
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .monospacedDigit()
                }
            }
            if entries.indices.contains(index) {
                ToolbarItem(placement: .topBarTrailing) { EntryMenu(index: index, entry: entries[index], onAction: onAction) }
            }
        }
        // One body of glass: the rest bar and the watch bar morph into each other.
        .safeAreaInset(edge: .bottom) {
            GlassEffectContainer {
                if timer.end != nil { RestBar(glassSpace: bottomBar) } else { WatchStartBar(card: index, glassSpace: bottomBar) }
            }
            .animation(.smooth, value: timer.end != nil)
        }
        .onAppear { follow(index) }
        .onChange(of: index) { _, i in follow(i) }
    }

    /// The watch's next set comes from the card on screen (`cur`), unless it is recording one.
    private func follow(_ i: Int) {
        guard model.watchRecording == nil, model.activeEntries.indices.contains(i),
              model.active?["cur"]?.numberValue != Double(i) else { return }
        model.changeActive { $0["cur"] = .number(Double(i)) }
    }
}

/// One exercise: its picture and sets (EntrySection), today's numbers, its record so far and its
/// last sessions.
private struct ExerciseCard: View {
    let index: Int
    let entry: AppModel.Object
    let next: Int?
    let onAction: (EntryAction) -> Void

    var body: some View {
        List {
            EntrySection(index: index, entry: entry, next: next, card: true, onAction: onAction)
            ExerciseRecordSections(id: entry["id"]?.stringValue ?? "", entry: entry)
        }
        .bentoListCanvas()
        .keyboardDismissal()
    }
}

// MARK: - Records

/// Today's four numbers against the best before, a chart of one of them over a chosen time, and
/// the last fourteen sessions.
private struct ExerciseRecordSections: View {
    @Environment(AppModel.self) private var model
    let id: String
    let entry: AppModel.Object
    @State private var metric = Metric.oneRM
    @State private var span = Span.months3

    enum Metric: String, CaseIterable, Identifiable {
        case heaviest, oneRM, bestSet, session
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .heaviest: "Heaviest weight"
            case .oneRM: "Best 1RM"
            case .bestSet: "Best set volume"
            case .session: "Session volume"
            }
        }
        var short: LocalizedStringKey {
            switch self {
            case .heaviest: "Weight"
            case .oneRM: "1RM"
            case .bestSet: "Set vol."
            case .session: "Session vol."
            }
        }
        func value(_ m: ExerciseRecords.Metrics) -> Double {
            switch self {
            case .heaviest: m.heaviest
            case .oneRM: m.best1RM
            case .bestSet: m.bestSet
            case .session: m.session
            }
        }
    }

    enum Span: String, CaseIterable, Identifiable {
        case month, months3, months6, year, all
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .month: "1M"
            case .months3: "3M"
            case .months6: "6M"
            case .year: "1Y"
            case .all: "All"
            }
        }
        var days: Int? { switch self { case .month: 31; case .months3: 92; case .months6: 183; case .year: 366; case .all: nil } }
    }

    private struct Point: Identifiable {
        let id: String
        let date: Date
        let value: Double
        let today: Bool
    }

    var body: some View {
        let formula = Stats.formula(model.root)
        let storedUnit = model.settings.unit
        let unit = Session.exerciseUnit(model.root, id)
        let show: (Double) -> Double = { Session.weightToDisplay($0, storedUnit: storedUnit, displayUnit: unit) }
        let now = ExerciseRecords.metrics([entry], formula: formula)
        let past = ExerciseRecords.history(model.root, exerciseId: id, formula: formula)
        let best = { (m: Metric) in past.map { m.value($0.metrics) }.max() ?? 0 }

        Section {
            VStack(spacing: DesignTokens.kpiGap) {
                TelemetryStrip {
                    cell(.heaviest, now, best(.heaviest), unit, convert: show)
                    cell(.oneRM, now, best(.oneRM), unit, convert: show)
                }
                TelemetryStrip {
                    cell(.bestSet, now, best(.bestSet), unit, convert: show)
                    cell(.session, now, best(.session), unit, convert: show)
                }
            }
            .bentoFlushSection()
        } header: {
            Text("This session’s numbers").editorialHeader()
        }

        Section {
            let points = chartPoints(past, now, convert: show)
            VStack(alignment: .leading, spacing: 10) {
                QuietInlineTabs(
                    label: "Number",
                    options: Metric.allCases.map { .init(value: $0, title: $0.short) },
                    selection: $metric
                )
                if let top = points.max(by: { $0.value < $1.value }) {
                    Text(tr("Best {0} on {1} · {2} sessions", "\(Format.number(top.value)) \(unit)",
                            top.date.formatted(.dateTime.day().month().locale(Theme.locale)), points.count))
                        .font(.subheadline)
                        .foregroundStyle(Theme.Ink.secondary)
                }
                chart(points, unit: unit)
                QuietInlineTabs(
                    label: "Time",
                    options: Span.allCases.map { .init(value: $0, title: $0.title) },
                    selection: $span
                )
            }
            .padding(.vertical, 2)
        } header: {
            Text("Records so far").editorialHeader()
        }
        .bentoRowSurface()

        Section {
            if past.isEmpty {
                Text("No earlier sessions yet.").foregroundStyle(Theme.Ink.secondary)
            }
            ForEach(past.suffix(14).reversed(), id: \.workoutId) { s in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Day.date(s.day)?.formatted(.dateTime.weekday(.abbreviated).day().month().locale(Theme.locale)) ?? s.day)
                            .font(.subheadline)
                            .foregroundStyle(Theme.Ink.primary)
                        let topText = s.metrics.top.map { "\(Format.number(show($0.w))) \(unit) × \(Int($0.r))" } ?? "–"
                        let velText = s.velocityLoss.map { " · −\(Int(($0 * 100).rounded()))% vel" } ?? ""
                        Text(verbatim: topText + velText)
                            .font(.caption)
                            .foregroundStyle(Theme.Ink.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: s.metrics.best1RM > 0 ? "1RM \(Format.number(show(s.metrics.best1RM)))" : "–")
                            .font(.system(.subheadline, design: .rounded).weight(.medium))
                            .foregroundStyle(Theme.Ink.primary)
                            .monospacedDigit()
                        Text(verbatim: "\(Format.number(show(s.metrics.session))) \(unit)")
                            .font(.caption)
                            .foregroundStyle(Theme.Ink.secondary)
                            .monospacedDigit()
                    }
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Last 14 sessions").editorialHeader()
        }
        .bentoRowSurface()
    }

    /// A number today against the best before: a record shows as a purple PR pill.
    private func cell(_ m: Metric, _ now: ExerciseRecords.Metrics, _ best: Double, _ unit: String, convert: (Double) -> Double) -> LedgerMetricCell {
        let v = m.value(now)
        let shownV = convert(v), shownBest = convert(best)
        return LedgerMetricCell(
            title: m.title,
            value: shownV > 0 ? "\(Format.number(shownV)) \(unit)" : "–",
            delta: v > 0 && v > best ? "PR" : nil,
            deltaColor: Theme.record,
            note: shownBest > 0 ? tr("Best before {0}", "\(Format.number(shownBest)) \(unit)") : String(localized: "First time")
        )
    }

    private func chartPoints(_ past: [ExerciseRecords.Session], _ now: ExerciseRecords.Metrics, convert: (Double) -> Double) -> [Point] {
        let cutoff = span.days.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: .now) }
        var out = past.compactMap { s -> Point? in
            guard let d = Day.date(s.day), cutoff.map({ d >= $0 }) ?? true, metric.value(s.metrics) > 0 else { return nil }
            return Point(id: s.workoutId, date: d, value: convert(metric.value(s.metrics)), today: false)
        }
        if metric.value(now) > 0 { out.append(Point(id: "today", date: .now, value: convert(metric.value(now)), today: true)) }
        return out
    }

    /// One series: quiet-luxury spline zoomed to the exercise's actual data range.
    @ViewBuilder
    private func chart(_ points: [Point], unit: String) -> some View {
        if points.count < 2 {
            Text(points.isEmpty ? "No sessions in this time." : "One session so far.")
                .font(.subheadline)
                .foregroundStyle(Theme.Ink.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            let splineData: [QuietSplineDatum] = points.map { p in
                let spoken = p.today
                    ? String(localized: "Today")
                    : p.date.formatted(.dateTime.day().month(.abbreviated).locale(Theme.locale))
                return QuietSplineDatum(
                    id: p.id,
                    date: p.date,
                    value: p.value,
                    valueText: "\(Format.number(p.value)) \(unit)",
                    spokenLabel: spoken,
                    emphasized: p.today
                )
            }
            QuietSplineChart(
                data: splineData,
                yAxisTitle: unit,
                accessibilityTitle: metric.title,
                includesZeroY: false,
                height: 176
            )
        }
    }
}
