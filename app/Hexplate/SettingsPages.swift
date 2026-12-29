import HexplateCore
import SwiftUI
import UserNotifications

/* The Settings pages with more than a few rows: modules, timer alerts, equipment, weekly sets per muscle and
   Look & Home. Every choice is stored in the synced profile, unless noted. */

/// A switch bound to a profile key. `fallback` is what an absent key means ("on unless false"
/// is true, "off unless true" is false).
struct ProfileToggle: View {
    @Environment(AppModel.self) private var model
    let title: LocalizedStringKey
    let key: String
    var fallback = false
    var subtitle: LocalizedStringKey?

    var body: some View {
        Toggle(isOn: Binding(get: { model.root[key].map { $0 == .bool(true) } ?? fallback }, set: { model.set(key, .bool($0)) })) {
            Text(title)
            if let subtitle { Text(subtitle) }
        }
    }
}

/// One selectable choice on a pushed Apple-style Settings choice page.
struct SettingsChoiceOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    var id: Value { value }
}

/// Native iOS Settings-style pushed single-choice page: each row pairs an option title
/// with a plain-language subtitle and a trailing accent checkmark, plus a concise footer.
struct SettingsChoicePage<Value: Hashable>: View {
    let title: LocalizedStringKey
    let options: [SettingsChoiceOption<Value>]
    let selection: Value
    let footer: LocalizedStringKey?
    let onSelect: (Value) -> Void

    init(
        title: LocalizedStringKey,
        options: [SettingsChoiceOption<Value>],
        selection: Value,
        footer: LocalizedStringKey? = nil,
        onSelect: @escaping (Value) -> Void
    ) {
        self.title = title
        self.options = options
        self.selection = selection
        self.footer = footer
        self.onSelect = onSelect
    }

    var body: some View {
        Form {
            Section {
                ForEach(options) { option in
                    let isSelected = option.value == selection
                    Button {
                        onSelect(option.value)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title)
                                    .foregroundStyle(Theme.Ink.primary)
                                Text(option.detail)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 2)
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            } footer: {
                if let footer { Text(footer) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Modules

struct ModulesPage: View {
    @Environment(AppModel.self) private var model

    static let info: [String: (title: LocalizedStringKey, about: LocalizedStringKey, icon: String)] = [
        "effort": ("Effort", "Tag how each set finished (Easy, Slowed, Limit) or rate RIR / 1–10 RPE and track effort in Analysis.", "gauge.with.dots.needle.67percent"),
        "plates": ("Plates and warm-ups", "The plates to load under every set, and warm-ups that build themselves.", "circle.circle"),
        "strength": ("Strength levels", "Beginner to Elite for your main lifts, measured against your body weight.", "medal"),
        "body": ("Body", "Weigh-ins, measurements, progress photos and your weight goal.", "scalemass"),
        "health": ("Health", "Apple Health, heart rate and recovery tips.", "heart"),
        "motivation": ("Motivation", "Streaks, challenges, badges, recaps and your year in Hexplate.", "flame"),
        "videos": ("Form videos", "Record silent form clips on any set and replay them with set stats.", "video"),
        "insights": ("Personal insights", "Experimental offline sleep and protein links in Analysis.", "chart.xyaxis.line"),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(Modules.ids, id: \.self) { id in
                    let m = Self.info[id]!
                    Toggle(isOn: Binding(get: { Modules.isOn(model.root, id) }, set: { on in model.change { Modules.set(&$0, id, on) } })) {
                        Label { Text(m.title); Text(m.about) } icon: { Image(systemName: m.icon) }
                    }
                }
            } footer: {
                Text("Off hides a part of the app. Nothing is deleted: switched back on, it is all there.")
            }
        }
        .navigationTitle("Modules")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Timer alerts

struct AlertsPage: View {
    @Environment(AppModel.self) private var model

    private var alerts: RestTimer.Alerts { .init(model.root) }

    var body: some View {
        Form {
            Section {
                ProfileToggle(title: "Play a sound", key: "sound", fallback: true)
                if alerts.sound {
                    Picker("Sound", selection: Binding(get: { alerts.kind }, set: { id in
                        model.change { $0["restSound"] = .string(id); $0["classicChime"] = .bool(id == "classic") }
                        AlertAudio.tone(id, onSilent: true)
                    })) {
                        ForEach(AlertAudio.sounds, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    ProfileToggle(title: "Play even on silent", key: "soundOnSilent", subtitle: "The sound plays even with the ring switch off. Music only turns down for it.")
                }
            } header: {
                Text("When a rest ends")
            } footer: {
                Text("A notification also tells you when rest is over while Hexplate is in the background.")
            }
            Section {
                ProfileToggle(title: "Vibrate", key: "vibrate", fallback: true)
                ProfileToggle(title: "Flash the screen", key: "timerFlash")
            } header: {
                Text("Haptics & screen")
            } footer: {
                Text("Triggers when a rest timer ends.")
            }
            Section {
                ProfileToggle(title: "Spoken cues", key: "spokenCues", subtitle: "Says your next set, “10 seconds” and “Rest is over”, and counts holds down.")
                if alerts.speak {
                    Picker("Speaking rate", selection: Binding(get: { model.root["speechRate"]?.stringValue ?? "normal" }, set: { model.set("speechRate", .string($0)) })) {
                        Text("Slow").tag("slow")
                        Text("Normal").tag("normal")
                        Text("Fast").tag("fast")
                    }
                    .pickerStyle(.segmented)
                    Button("Try it", systemImage: "play.fill") {
                        let unit = model.settings.unit
                        AlertAudio.say(tr("Set {0}", 1) + ", " + WrappedCards.plural(unit == "lb" ? "{0} pound" : "{0} kilo", unit == "lb" ? "{0} pounds" : "{0} kilos", 60, "60")
                                       + ", " + WrappedCards.plural("{0} rep", "{0} reps", 8, 8), rate: alerts.rate, onSilent: alerts.onSilent, flush: true)
                    }
                }
            } footer: {
                Text("Only while the app is on screen. Music turns down for a moment, it never stops.")
            }
        }
        .navigationTitle("Timer alerts")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Equipment

struct EquipmentPage: View {
    @Environment(AppModel.self) private var model
    @State private var removing: [String: JSONValue]?

    var body: some View {
        let gyms = Gyms.all(model.root), gym = Gyms.active(model.root)
        Form {
            if !gyms.isEmpty {
                Section {
                    Picker("Active gym", selection: Binding(get: { gyms.firstIndex { $0["id"] == gym?["id"] } ?? -1 }, set: { i in
                        guard gyms.indices.contains(i), let id = gyms[i]["id"] else { return }
                        let now = model.now
                        model.change { Gyms.switchTo(&$0, id, now: now) }
                    })) {
                        if gym == nil { Text("Pick a gym").tag(-1) }
                        ForEach(gyms.indices, id: \.self) { i in Text(verbatim: Gyms.label(gyms[i])).tag(i) }
                    }
                } header: {
                    Text("Your gym")
                } footer: {
                    Text("Plates, dumbbells and bars are kept per gym. Switch gyms and all of it switches.")
                }
            }
            Section {
                NavigationLink { PlatesEditor() } label: {
                    LabeledContent("Plates", value: Equipment.ownsPlates(model.root) ? String(localized: "Your own") : String(localized: "Standard set"))
                }
                NavigationLink { DumbbellsEditor() } label: {
                    LabeledContent("Dumbbells", value: Equipment.ownsNoDumbbells(model.root) ? String(localized: "None")
                                   : Equipment.dumbbells(model.root).isEmpty ? String(localized: "Any weight") : tr("{0} weights", Equipment.dumbbells(model.root).count))
                }
                NavigationLink("Your bars") { BarsEditor() }
            } header: {
                if let gym { Text("Equipment at \(Gyms.label(gym))") }
            } footer: {
                Text("What your gym has. Warm-ups and the plate calculator load from it.")
            }
            Section {
                if !gyms.isEmpty {
                    ProfileToggle(title: "Filter by equipment", key: "equipFilterOn",
                                  subtitle: "The exercise library and picker show only what the active gym can do.")
                }
                ForEach(gyms.indices, id: \.self) { i in
                    NavigationLink { GymEditor(id: gyms[i]["id"]) } label: {
                        LabeledContent(Gyms.label(gyms[i]), value: tr("{0} equipment types", ExerciseCatalog.equipment(of: gyms[i]).count))
                    }
                    .swipeActions { Button("Delete", role: .destructive) { removing = gyms[i] } }
                }
                NavigationLink { GymEditor(id: nil) } label: { Label("Add a gym", systemImage: "plus") }
            } header: {
                Text("Gyms")
            } footer: {
                if gyms.isEmpty { Text("Train in more than one place? Add a gym for each, and each keeps its own plates, dumbbells and bars.") }
            }
            Section {
                NavigationLink("Plate calculator") { PlateCalculator().navigationTitle("Plate calculator").navigationBarTitleDisplayMode(.inline) }
            }
        }
        .navigationTitle("Equipment")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete this gym?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let id = removing?["id"] { let now = model.now; model.change { Gyms.remove(&$0, id, now: now) } }
                removing = nil
            }
        } message: {
            Text("\(Gyms.label(removing)) and its equipment lists will be removed.")
        }
    }
}

/// A gym's name and what it has. A new one starts with the plates,
/// dumbbells and bars set now.
private struct GymEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: JSONValue?
    @State private var name = ""
    @State private var have: Set<String> = []
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                TextField("Name, like Home or Gym", text: $name)
            } footer: {
                Text(id == nil ? "It starts with the plates, dumbbells and bars you have set now. Change them once it is the active gym."
                     : "Name it after where you train, then tick what you have there.")
            }
            Section {
                ForEach(model.catalog.meta.equipment, id: \.self) { eq in
                    Button { if have.contains(eq) { have.remove(eq) } else { have.insert(eq) } } label: {
                        HStack {
                            Text(verbatim: Format.capWords(tr(eq)))
                            Spacer()
                            if have.contains(eq) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Equipment")
            } footer: {
                Text("Body-weight exercises are always available, unless they need a pull-up bar or a bench.")
            }
        }
        .navigationTitle(id == nil ? "Add a gym" : "Edit gym")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces), eq = model.catalog.meta.equipment.filter(have.contains), now = model.now
                model.change { s in
                    if let id { Gyms.edit(&s, id, name: n, equipment: eq) } else { Gyms.add(&s, name: n, equipment: eq, now: now) }
                }
                dismiss()
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let p = Gyms.all(model.root).first { $0["id"] == id }
            name = p?["name"]?.stringValue ?? ""
            have = Set(p.map { ExerciseCatalog.equipment(of: $0) } ?? [])
        }
    }
}

private struct PlatesEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let unit = model.settings.unit
        let have = Dictionary(Plates.inventory(model.root).map { (Format.number($0.w, decimals: 2), $0.n) }, uniquingKeysWith: { a, _ in a })
        Form {
            Section {
                ForEach(Equipment.plateSizes[unit] ?? [], id: \.self) { w in
                    let n = have[Format.number(w, decimals: 2)] ?? 0
                    Stepper(value: Binding(get: { n }, set: { v in let now = model.now; model.change { Equipment.settingPlates(&$0, w, v, now: now) } }), in: 0...20) {
                        LabeledContent("\(Format.number(w, decimals: 2)) \(unit)", value: tr(n == 1 ? "{0} pair" : "{0} pairs", n))
                    }
                }
            } footer: {
                Text("Pairs of each plate. Without a list of your own, a standard rack of six pairs is assumed.")
            }
            if Equipment.ownsPlates(model.root) {
                Section {
                    Button("Back to the standard set", systemImage: "arrow.counterclockwise") { let now = model.now; model.change { Equipment.standardPlates(&$0, now: now) } }
                }
            }
        }
        .navigationTitle("Plates")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DumbbellsEditor: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        let unit = model.settings.unit
        let list = Equipment.dumbbells(model.root)
        let save = { (ws: [Double]) in let now = model.now; model.change { Equipment.settingDumbbells(&$0, ws, now: now) } }
        Form {
            Section {
                Toggle(isOn: Binding(get: { Equipment.ownsNoDumbbells(model.root) }, set: { on in let now = model.now; model.change { Equipment.settingNoDumbbells(&$0, on, now: now) } })) {
                    Text("I own no dumbbells")
                    Text("Dumbbell lifts stay out of the library and the picker.")
                }
            }
            if !Equipment.ownsNoDumbbells(model.root) {
                Section {
                    if list.isEmpty { Text("No list yet, so dumbbell lifts step by their increment as usual.").foregroundStyle(.secondary) }
                    ForEach(list, id: \.self) { w in Text(verbatim: "\(Format.number(w, decimals: 2)) \(unit)") }
                        .onDelete { idx in save(list.enumerated().filter { !idx.contains($0.offset) }.map(\.element)) }
                    HStack {
                        TextField(tr("Weight ({0})", unit), text: $draft).keyboardType(.decimalPad)
                        Button("Add") {
                            if let w = Double(draft.replacingOccurrences(of: ",", with: ".")), w > 0 { save(list + [w]); draft = "" }
                        }
                    }
                } footer: {
                    Text("The weights you own, one bell each.")
                }
                Section {
                    let preset = Equipment.dumbbellPreset(model.root)
                    Button(tr("Fill in {0} to {1} {2}, every {3}", Format.number(preset[0]), Format.number(preset.last!), unit, Format.number(preset[1] - preset[0]))) { save(preset) }
                    if !list.isEmpty { Button("Clear the list", role: .destructive) { save([]) } }
                }
            }
        }
        .keyboardDismissal()
        .navigationTitle("Dumbbells")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct BarsEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let unit = model.settings.unit
        Form {
            Section {
                ForEach(Equipment.barTypes, id: \.self) { eq in
                    let w = Equipment.barWeight(model.root, eq)
                    Stepper(value: Binding(get: { w }, set: { v in model.change { Equipment.settingBar(&$0, eq, v) } }), in: 0...100, step: unit == "lb" ? 5 : 2.5) {
                        LabeledContent(Format.capWords(tr(eq)), value: "\(Format.number(w)) \(unit)")
                    }
                }
            } footer: {
                Text("What the bars at your gym weigh. Every exercise with that bar counts plates from it, unless you gave the exercise its own. Logged weights stay totals.")
            }
            if model.root["barDefaults"]?.object?[unit] != nil {
                Section {
                    Button("Back to the standard bars", systemImage: "arrow.counterclockwise") {
                        model.change { s in for eq in Equipment.barTypes { Equipment.settingBar(&s, eq, 0) } }
                    }
                }
            }
        }
        .navigationTitle("Your bars")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Weekly sets per muscle

struct MuscleTargetsEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let own = model.root["muscleTargets"]?.object ?? [:]
        let hasPriority = !(model.root["musclePriority"]?.object?.isEmpty ?? true)
        Form {
            Section {
                ForEach(Stats.defaultTargets, id: \.slug) { slug, def in
                    let range = own[slug]?.arrayValue?.compactMap(\.numberValue) ?? def
                    let lo = range.first ?? def[0], hi = range.count > 1 ? range[1] : def[1]
                    let priority = AutoRegulation.effectiveMusclePriority(model.root, slug: slug)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(LocalizedStringKey(model.catalog.muscleName(slug))).font(.headline)
                            Spacer()
                            if priority == nil {
                                Text("Custom")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                        }
                        Picker("Priority", selection: Binding<AutoRegulation.MusclePriority?>(
                            get: { priority },
                            set: { next in
                                guard let next else { return }
                                model.change { AutoRegulation.setMusclePriority(&$0, slug: slug, priority: next) }
                            }
                        )) {
                            Text("Maintain").tag(Optional(AutoRegulation.MusclePriority.maintain))
                            Text("Normal").tag(Optional(AutoRegulation.MusclePriority.normal))
                            Text("Focus").tag(Optional(AutoRegulation.MusclePriority.focus))
                        }
                        .pickerStyle(.segmented)
                        Stepper(value: Binding(get: { lo }, set: { set(slug, [$0, hi], def) }), in: 0...40) { LabeledContent("Low end", value: "\(Int(lo))") }
                        Stepper(value: Binding(get: { hi }, set: { set(slug, [lo, $0], def) }), in: 0...40) { LabeledContent("High end", value: "\(Int(hi))") }
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("Starting points from hypertrophy research: below the low end is room for more, past the high end extra sets stop paying. Pick 1–2 Focus muscles for a 4–8 week mesocycle; presets write directly into your weekly bands.")
            }
            if !own.isEmpty || hasPriority {
                Section {
                    Button("Back to the defaults", systemImage: "arrow.counterclockwise") {
                        model.change {
                            $0["muscleTargets"] = nil
                            $0["musclePriority"] = nil
                        }
                    }
                }
            }
        }
        .navigationTitle("Weekly sets per muscle")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// muscle-targets.js withTarget: kept in order, dropped again when it is the default.
    /// Clears `musclePriority[slug]` whenever a manual edit no longer matches the stored preset band.
    private func set(_ slug: String, _ range: [Double], _ def: [Double]) {
        var r = range.map { max(0, min(40, $0.rounded())) }
        if r[1] < r[0] { r.swapAt(0, 1) }
        model.change { s in
            var all = s["muscleTargets"]?.object ?? [:]
            all[slug] = r == def ? nil : .array(r.map { .number($0) })
            s["muscleTargets"] = all.isEmpty ? nil : .object(all)
            if var prios = s["musclePriority"]?.object,
               let raw = prios[slug]?.stringValue,
               let p = AutoRegulation.MusclePriority(rawValue: raw),
               let expected = AutoRegulation.targetBand(for: slug, priority: p),
               r != expected {
                prios[slug] = nil
                s["musclePriority"] = prios.isEmpty ? nil : .object(prios)
            }
        }
    }
}

// MARK: - Look & Home

struct LookPage: View {
    @Environment(AppModel.self) private var model
    @AppStorage("appearance") private var appearance = "system"
    @State private var icon = UIApplication.shared.alternateIconName

    /// The swatches for one client's accent (all of them when the colour is the same everywhere).
    @ViewBuilder private func accentSection(_ client: Accent.Client, title: LocalizedStringResource?) -> some View {
        let picked = Accent.id(model.root, for: client)
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                ForEach(Theme.accents) { a in
                    Button { model.set(Accent.key(for: client, split: Accent.isSplit(model.root)), .string(a.id)) } label: {
                        Circle()
                            .fill(a.color)
                            .frame(width: 40, height: 40)
                            .overlay {
                                if picked == a.id {
                                    Image(systemName: "checkmark")
                                        .font(.headline)
                                        .foregroundStyle(Theme.ink)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(a.name))
                    .accessibilityAddTraits(picked == a.id ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
        } header: {
            if let title { Text(title) }
        } footer: {
            if client == .phone, picked != Theme.accentId { Text("Close Hexplate and open it again to see the new colour.") }
        }
    }

    static let icons: [(id: String?, name: LocalizedStringResource, preview: String)] = [
        (nil, "Original", "IconPreview-Original"), ("AppIcon-Light", "Light", "IconPreview-Light"), ("AppIcon-Mono", "Mono", "IconPreview-Mono"),
        ("AppIcon-Blue", "Blue", "IconPreview-Blue"), ("AppIcon-Orange", "Orange", "IconPreview-Orange"),
        ("AppIcon-Pink", "Pink", "IconPreview-Pink"), ("AppIcon-Purple", "Purple", "IconPreview-Purple"),
    ]

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Theme", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
            }
            Section {
                Toggle("Same colour everywhere", isOn: Binding(get: { !Accent.isSplit(model.root) }, set: { model.set("accentSplit", .bool(!$0)) }))
            } header: {
                Text("Accent color")
            } footer: {
                Text("Off: one colour for this phone, one for Apple Watch and one for the web. You can also change them on the web.")
            }
            if Accent.isSplit(model.root) {
                accentSection(.phone, title: "iPhone")
                accentSection(.watch, title: "Apple Watch")
                accentSection(.web, title: "Web")
            } else {
                accentSection(.phone, title: nil)
            }
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Self.icons, id: \.preview) { v in
                            Button {
                                UIApplication.shared.setAlternateIconName(v.id) { _ in icon = UIApplication.shared.alternateIconName }
                            } label: {
                                VStack(spacing: 6) {
                                    Image(v.preview).resizable().frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 14))
                                        .overlay { RoundedRectangle(cornerRadius: 14).stroke(icon == v.id ? Theme.accent : .clear, lineWidth: 3) }
                                    Text(v.name).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(icon == v.id ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 6)
                }
            } header: {
                Text("App icon")
            } footer: {
                Text("Just for this phone.")
            }
            Section {
                if Modules.isOn(model.root, "health") {
                    ProfileToggle(title: "Recovery tips", key: "recoveryHint", fallback: true, subtitle: "Which muscles are still recovering and what to train instead.")
                }
                ProfileToggle(title: "Weekly sets on Today", key: "homeMuscleSets", subtitle: "Sets per muscle this week, against the range each aims for.")
            } header: {
                Text("On Today")
            }
            if Modules.isOn(model.root, "body") || Modules.isOn(model.root, "motivation") {
                Section {
                    if Modules.isOn(model.root, "body") {
                        ProfileToggle(title: "Body weight", key: "showWeightCard", fallback: true, subtitle: "Your latest weigh-in and a quick way to log today’s.")
                    }
                    if Modules.isOn(model.root, "motivation") {
                        ProfileToggle(title: "Monthly challenges", key: "monthlyChallenges", fallback: true,
                                      subtitle: "Tracks monthly workout goals and awards badges on your trophy shelf.")
                    }
                } header: {
                    Text("On Profile")
                }
            }
        }
        .navigationTitle("Look & Home")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings → Apple Watch: connection status, Watch Apple Health guidance, and log export.
struct WatchSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var logURL: URL?

    private var status: WatchLinkStatus { WatchLinkStatus.shared }

    private var watchHealthLabel: String {
        switch status.watchHealth {
        case "on": String(localized: "On")
        case "off": String(localized: "Off")
        case "denied": String(localized: "Denied")
        default: String(localized: "Unknown")
        }
    }

    private var needsWatchHealthNotice: Bool {
        status.watchHealth == "off" || status.watchHealth == "denied"
    }

    var body: some View {
        Form {
            if needsWatchHealthNotice {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Turn on Apple Health on the Watch to open it automatically")
                                .font(.subheadline.weight(.semibold))
                            Text("Enable Apple Health on iPhone, then open Hexplate on Apple Watch once to grant Health access.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Status") {
                LabeledContent("Paired", value: String(localized: status.isPaired ? "Yes" : "No"))
                LabeledContent("Watch app installed", value: String(localized: status.isWatchAppInstalled ? "Yes" : "No"))
                LabeledContent("Reachable", value: String(localized: status.isReachable ? "Yes" : "No"))
                LabeledContent("Watch Apple Health", value: watchHealthLabel)
                if let version = status.watchVersion {
                    LabeledContent("Watch version", value: version)
                }
                if let at = status.watchStatusAt {
                    LabeledContent("Last update") {
                        Text(at, style: .relative)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Toggle("Experimental velocity RIR hint", isOn: Binding(
                    get: { model.root["velRirHint"] == .bool(true) },
                    set: { model.set("velRirHint", $0 ? .bool(true) : nil) }
                ))
                .disabled(!Modules.isOn(model.root, "effort"))
            } header: {
                Text("Experimental")
            } footer: {
                Text("Shows a non-binding RIR estimate after 5+ reps using relative wrist speed. Never overwrites your logged RIR or RPE.")
            }

            Section {
                if let logURL {
                    ShareLink("Share Watch Link Log", item: logURL)
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                if status.logLineCount > 0 {
                    Text("Records Watch connection and launch events for troubleshooting. (\(status.logLineCount) lines)")
                } else {
                    Text("Records Watch connection and launch events for troubleshooting.")
                }
            }
        }
        .navigationTitle("Apple Watch")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            logURL = WatchBridge.shared.prepareLogShareURL()
        }
    }
}

/// Settings → Workout → Warm-up ramp: custom compound warm-up ladder (empty bar or % of work weight).
struct WarmupRampEditor: View {
    @Environment(AppModel.self) private var model
    @State private var steps: [Session.WarmupStep] = []
    @State private var isCustom = false
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                ForEach(steps.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(tr("Warm-up {0}", i + 1))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.Ink.primary)
                            Spacer()
                            Toggle("Empty bar", isOn: Binding(
                                get: { steps[i].bar },
                                set: { on in
                                    steps[i].bar = on
                                    if !on && !Session.warmupPctRange.contains(steps[i].pct) {
                                        steps[i].pct = 50
                                    }
                                    save()
                                }
                            ))
                            .labelsHidden()
                            Text("Empty bar")
                                .font(.caption)
                                .foregroundStyle(Theme.Ink.secondary)
                        }
                        if !steps[i].bar {
                            Stepper(
                                value: Binding(
                                    get: { steps[i].pct },
                                    set: { steps[i].pct = $0; save() }
                                ),
                                in: Session.warmupPctRange,
                                step: 5
                            ) {
                                LabeledContent("Load", value: "\(steps[i].pct)%")
                                    .monospacedDigit()
                            }
                        }
                        Stepper(
                            value: Binding(
                                get: { steps[i].reps },
                                set: { steps[i].reps = $0; save() }
                            ),
                            in: Session.warmupRepsRange
                        ) {
                            LabeledContent("Reps", value: "\(steps[i].reps)")
                                .monospacedDigit()
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onDelete { offsets in
                    guard steps.count > Session.warmupRampMinSteps else { return }
                    steps.remove(atOffsets: offsets)
                    save()
                }
                if steps.count < Session.warmupRampMaxSteps {
                    Button("Add warm-up step", systemImage: "plus") {
                        let nextPct = min(Session.warmupPctRange.upperBound, max(Session.warmupPctRange.lowerBound, (steps.last.map { $0.bar ? 50 : $0.pct + 15 } ?? 50)))
                        steps.append(Session.WarmupStep(bar: false, pct: nextPct, reps: max(1, (steps.last?.reps ?? 5) - 2)))
                        save()
                    }
                }
            } header: {
                Text("Warm-up steps")
            } footer: {
                Text("Applies to compound lifts at 30 kg (66 lb) or above. Empty-bar steps are skipped on dumbbells and machines; lighter and isolation lifts stay adaptive.")
            }

            if isCustom {
                Section {
                    Button("Reset to default", systemImage: "arrow.counterclockwise") {
                        model.change { Session.setWarmupRamp(&$0, nil) }
                        steps = Session.defaultWarmupRamp
                        isCustom = false
                    }
                }
            }
        }
        .navigationTitle("Warm-up ramp")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let custom = Session.warmupRamp(model.root) {
                steps = custom
                isCustom = true
            } else {
                steps = Session.defaultWarmupRamp
                isCustom = false
            }
        }
    }

    private func save() {
        isCustom = true
        let updated = steps
        model.change { Session.setWarmupRamp(&$0, updated) }
    }
}

/// Settings → Reminders → Send test notification: one in five seconds, the app closed or not.
func sendTestNotification() {
    Task {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Workout day")
        content.body = String(localized: "This is how your reminders will look.")
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: "test-notification", content: content,
                                                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)))
    }
}
