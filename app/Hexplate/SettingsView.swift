import HexplateCore
import SwiftUI
import UniformTypeIdentifiers

/// On-demand JSON backup payload for `ShareLink` so exported backups strip `dailyHealth` by default
/// and encode lazily inside the throwing `DataRepresentation` closure (zero eager encoding per render).
nonisolated struct BackupJSONExport: Transferable, Sendable {
    let root: [String: JSONValue]
    let includeDailyHealth: Bool
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { item in
            try StateDocument(root: item.root).backupExportData(includeDailyHealth: item.includeDailyHealth)
        }
        .suggestedFileName { $0.filename }
    }
}

extension AppModel {
    /// Sets one top-level setting; nil removes it.
    func set(_ key: String, _ value: JSONValue?) { change { $0[key] = value } }

    /// The state file as it is, for internal reference.
    var stateFileURL: URL { URL.applicationSupportDirectory.appending(path: "Hexplate/state.json") }

    /// Opt-in flag controlling whether `dailyHealth` is included in exported JSON backups (default false).
    var exportDailyHealth: Bool { root["exportDailyHealth"] == .bool(true) }

    /// Lazy backup JSON payload honoring `exportDailyHealth`.
    var backupExportItem: BackupJSONExport {
        BackupJSONExport(root: root, includeDailyHealth: exportDailyHealth, filename: "hexplate-backup-\(today).json")
    }

    /// A CSV file in the temporary folder, for the share sheet.
    func csvFile(_ name: String, _ text: String) -> URL? {
        let url = URL.temporaryDirectory.appending(path: "hexplate-\(name)-\(today).csv")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            errorMessage = String(localized: "The CSV could not be written. \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(HealthService.self) private var healthService
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("health") private var health = false
    @AppStorage(Theme.languageKey) private var language = Theme.language
    @State private var importing = false
    @State private var healthNote: String?

    @State private var choosingPlan = false

    /// The root is a short list of pages, grouped into five domains.
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { ModulesPage() } label: {
                        row("Modules", "square.grid.2x2.fill", value: "\(Modules.ids.filter { Modules.isOn(model.root, $0) }.count) / \(Modules.ids.count)")
                    }
                    page("Units & language", "globe", value: Theme.endonym(language)) { units }
                    NavigationLink { LookPage() } label: { row("Look & Home", "paintpalette.fill", value: themeName) }
                } header: {
                    Text("General & Language").editorialHeader()
                }
                .bentoRowSurface()
                Section {
                    page("Workout", "figure.strengthtraining.traditional") { workout }
                    NavigationLink { AlertsPage() } label: { row("Timer alerts", "speaker.wave.2.fill") }
                    page("Reminders", "bell.fill") { reminders }
                    page("Plan & schedule", "calendar") { plan }
                    NavigationLink { EquipmentPage() } label: { row("Equipment", "scalemass.fill") }
                } header: {
                    Text("Training & Equipment").editorialHeader()
                }
                .bentoRowSurface()
                Section {
                    page("Server", "server.rack", value: String(localized: ServerSync.shared.paired ? "Connected" : "Off")) { ServerSection() }
                } header: {
                    Text("AI Coach & Sync").editorialHeader()
                }
                .bentoRowSurface()
                Section {
                    if Modules.isOn(model.root, "health") {
                        page("Apple Health", "heart.fill", value: String(localized: health ? "On" : "Off")) { healthPage }
                    }
                    NavigationLink { WatchSettingsPage() } label: {
                        row("Apple Watch", "applewatch", value: watchSummary)
                    }
                } header: {
                    Text("Health & Devices").editorialHeader()
                }
                .bentoRowSurface()
                Section {
                    page("Data & backup", "folder.fill") { data }
                } header: {
                    Text("Data & Export").editorialHeader()
                } footer: {
                    Text(verbatim: "Hexplate \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                        .frame(maxWidth: .infinity).padding(.top, 12)
                }
                .bentoRowSurface()
            }
            .bentoListCanvas()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
            .sheet(isPresented: $importing) { ImportView() }
            .sheet(isPresented: $choosingPlan) { StarterPlanSheet() }
        }
    }

    private var themeName: String {
        String(localized: appearance == "light" ? "Light" : appearance == "dark" ? "Dark" : "System")
    }

    private var watchSummary: String {
        let s = WatchLinkStatus.shared
        guard s.isPaired else { return String(localized: "Not paired") }
        guard s.isWatchAppInstalled else { return String(localized: "Not installed") }
        return String(localized: "Connected")
    }

    private var warmupRampSummary: String {
        guard let steps = Session.warmupRamp(model.root) else { return String(localized: "Default") }
        return tr(steps.count == 1 ? "{0} set" : "{0} sets", steps.count)
    }

    // MARK: Pages

    @ViewBuilder private var workout: some View {
        Section("Logging") {
            if Modules.isOn(model.root, "effort") {
                choiceRow(
                    title: "Effort per set",
                    subtitle: "Optional effort tags (Easy, Slowed, Limit) or legacy RIR / 1–10 RPE.",
                    options: Self.effortOptions,
                    selection: EffortStop.settingsChoice(model.root),
                    footer: "Effort tags record what happened on the last rep without guessing numbers. Switching scales never deletes past ratings."
                ) { next in
                    model.set("effort", .string(next))
                }
            }
            ProfileToggle(title: "Compare sets with last time", key: "setTrend", fallback: true,
                          subtitle: "A small ↑, = or ↓ on each set you finish, against the same set last time.")
            ProfileToggle(title: "In-workout load suggestions", key: "autoRegSuggest", fallback: true,
                          subtitle: "Suggests a small weight adjustment for remaining sets when a set feels much heavier or lighter than planned.")
            choiceRow(
                title: "Nutrition phase",
                subtitle: "Adjusts stall deload patience when cutting.",
                options: Self.nutritionPhaseOptions,
                selection: AutoRegulation.nutritionPhaseOverride(model.root),
                footer: "In a deficit, stall deloads wait 1 extra session when load suggestions are on."
            ) { next in
                model.set("nutritionPhaseOverride", next == .auto ? nil : .string(next.rawValue))
            }
            ProfileToggle(title: "Collapse completed exercises", key: "collapseCompleted", subtitle: "A finished exercise folds into one line.")
        }
        if Modules.isOn(model.root, "plates") {
            Section("Warm-ups") {
                choiceRow(
                    title: "Automatic warm-ups",
                    subtitle: "Builds progressive lighter sets before your first working set.",
                    key: "warmupAuto",
                    options: Self.warmupAutoOptions,
                    fallback: "off",
                    footer: "Skipped for cardio, timed sets, very light loads and exercises that already have warm-up sets. Customize percentages in Warm-up ramp."
                )
                if let mode = model.root["warmupAuto"]?.stringValue, mode != "off" {
                    NavigationLink { WarmupRampEditor() } label: {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Warm-up ramp")
                                    .foregroundStyle(Theme.Ink.primary)
                                Text("Custom load percentages and reps for compound warm-ups.")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(warmupRampSummary)
                                .foregroundStyle(Theme.Ink.secondary)
                                .layoutPriority(1)
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
        Section {
            stepper("Rest timer", "restSec", fallback: 90, range: 0...600, step: 15,
                    subtitle: "Default countdown between working sets.")
            stepper("Rest-pause rest", "restPauseSec", fallback: 15, range: 5...120, step: 5,
                    subtitle: "Short pause between rest-pause or Myo-Reps mini-sets.")
            Picker(selection: Binding(get: { model.root["warmupRestSec"]?.numberValue ?? -1 }, set: { model.set("warmupRestSec", $0 < 0 ? nil : .number($0)) })) {
                Text("Like the work sets").tag(-1.0)
                Text("No timer").tag(0.0)
                ForEach([15.0, 30, 45, 60, 90, 120], id: \.self) { Text(Format.seconds($0)).tag($0) }
            } label: {
                Text("Rest between warm-ups")
                Text("The last warm-up still gets the full rest before your first work set.")
            }
        } header: {
            Text("Rest")
        } footer: {
            Text("Each exercise can have its own rest too. Set it in the exercise settings of a routine.")
        }
        Section("Before and during") {
            if Modules.isOn(model.root, "body") {
                ProfileToggle(title: "Weigh in before workouts", key: "weighIn", fallback: true,
                              subtitle: "Asks for your body weight when a workout starts. Off starts the session straight away.")
            }
            ProfileToggle(title: "Keep screen awake", key: "keepAwake", fallback: true,
                          subtitle: "The screen stays on while a workout is running, so you don’t have to unlock your phone between sets.")
            picker("Exercise animations", "gifSize", [("full", "Full"), ("mini", "Small"), ("off", "Off")], fallback: "full",
                   subtitle: "Demo preview size shown on each exercise during a workout.")
        }
        Section("Fine-tuning") {
            choiceRow(
                title: "Default progression",
                subtitle: "How new exercises automatically increase weight, reps or sets.",
                key: "progDefault",
                options: Self.progressionOptions,
                fallback: "linear",
                footer: "Applied to new exercises by default. You can override the progression rule on any individual exercise in a routine."
            )
            ProfileToggle(title: "Keep timing after target", key: "timedSetOvertime",
                          subtitle: "Timed sets continue up to 15 extra minutes. Tap Done to log the actual duration.")
        }
    }

    @ViewBuilder private var reminders: some View {
        ReminderSection()
        Section {
            NavigationLink { GymReminderPage() } label: {
                LabeledContent("Gym reminder", value: String(localized: GymReminder.shared.on ? "On" : "Off"))
            }
        } footer: {
            Text("A nudge when you walk into your gym.")
        }
        Section {
            Button("Send test notification", systemImage: "bell.badge") { sendTestNotification() }
        } footer: {
            Text("Arrives in five seconds, so you can lock the phone and see how it looks.")
        }
    }

    @ViewBuilder private var plan: some View {
        Section {
            picker("Week starts on", "weekStart", [(1, "Monday"), (0, "Sunday")], fallback: 1,
                   subtitle: "First day of the week for volume targets, streaks and calendars.")
            if Schedule.scheduleMode(model.root) == "rotation" {
                picker("Workouts per week", "weekTarget", [(0, "Off")] + (1...7).map { ($0, "\($0)") }, fallback: 0, zeroIsNil: true)
            }
        } footer: {
            if Schedule.scheduleMode(model.root) == "rotation" { Text("A countdown of the week’s workouts on Home. Off says nothing.") }
        }
        Section {
            NavigationLink {
                MuscleTargetsEditor()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weekly sets per muscle")
                    Text("Set weekly volume targets and Focus / Maintain priorities per muscle.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
            Button {
                choosingPlan = true
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Load starter plan")
                        Text("Add a ready-made beginner routine without deleting past workouts.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                } icon: {
                    Image(systemName: "list.clipboard")
                }
            }
        }
    }

    @ViewBuilder private var units: some View {
        Section {
            // ponytail: read at launch (Theme.language), so a switch shows after Hexplate is opened again.
            Picker("Language", selection: $language) {
                ForEach(Theme.languages, id: \.self) { Text(verbatim: Theme.endonym($0)).tag($0) }
            }
            .onChange(of: language) { Theme.applyLanguage(language) }
            if let pack = ExerciseNames.packKey[language] {
                Toggle(isOn: Binding(get: { model.root["enParens"]?.object?[pack] != .bool(false) }, set: { v in setNameChoice("enParens", v) })) {
                    Text("English exercise names")
                    Text("Show the English name in parentheses next to the translated one.")
                }
                .disabled(model.root["enOnly"]?.object?[pack] == .bool(true))
                Toggle(isOn: Binding(get: { model.root["enOnly"]?.object?[pack] == .bool(true) }, set: { v in setNameChoice("enOnly", v) })) {
                    Text("English names only")
                    Text("Replace the translated names with the original English ones.")
                }
            }
        } footer: {
            if language != Theme.language {
                Text("Close Hexplate and open it again to switch the language.").foregroundStyle(Theme.accent)
            }
        }
        Section {
            picker("Weight unit", "unit", [("kg", "kg"), ("lb", "lb")], fallback: "kg",
                   subtitle: "Default unit for logging and totals. You can still switch kg/lb per exercise.")
            picker("Weight decimals", "wdec", [(1, "1"), (2, "2")], fallback: 1,
                   subtitle: "Maximum decimal places shown (e.g. 62.25 vs 62.3).")
            picker("Speed unit", "speedUnit", [("kmh", "km/h"), ("mph", "mph")], fallback: model.settings.speedUnit,
                   subtitle: "Used for cardio speed (treadmill, bike).")
            choiceRow(
                title: "1RM formula",
                subtitle: "Formula used to estimate your 1-rep max from multi-rep sets.",
                key: "oneRmFormula",
                options: Self.oneRmFormulaOptions,
                fallback: "epley",
                footer: "Estimates your 1-rep max (1RM) from multi-rep sets for Strength levels and progress charts. Changing it recalculates charts immediately."
            )
        }
        Section {
            ProfileToggle(title: "Count warm-ups in volume", key: "volumeWarmups",
                          subtitle: "Handy when you compare with another app. Records ignore warm-ups either way.")
            ProfileToggle(title: "Count body weight in bodyweight lifts", key: "volumeBodyweight",
                          subtitle: "Pull-ups, dips and push-ups add your nearest weigh-in to their volume. Records stay as logged.")
        }
        if Modules.isOn(model.root, "strength") {
            Section {
                picker("Sex", "sex", [("", "Not set"), ("male", "Male"), ("female", "Female")], fallback: "")
                numberRow("Birth year", "birthYear", decimals: 0)
                numberRow("Goal weight (\(model.settings.unit))", "targetW", decimals: 1)
            } header: {
                Text("About you")
            } footer: {
                Text("Sex and birth year set strength level standards; goal weight draws a target line on your weight chart.")
            }
        }
    }

    /// `enParens` / `enOnly` are kept per pack key ("zh-TW" or "ja") of the language being picked.
    private func setNameChoice(_ key: String, _ on: Bool) {
        guard let pack = ExerciseNames.packKey[language] else { return }
        model.change { s in
            var m = s[key]?.object ?? [:]
            m[pack] = .bool(on)
            s[key] = .object(m)
            ExerciseNames.style = ExerciseNames.style(language: Theme.language, profile: s)
        }
    }

    private var healthActive: Bool {
        #if DEBUG
        if healthService.isDebugFakeActive { return true }
        #endif
        return health
    }

    @ViewBuilder private var healthPage: some View {
        Section {
            Toggle("Apple Health", isOn: $health)
                .onChange(of: health) {
                    guard health else {
                        WatchBridge.shared.send()
                        return
                    }
                    Task {
                        if !(await healthService.authorise()) {
                            health = false
                            healthNote = String(localized: "Apple Health is not available.")
                        }
                        WatchBridge.shared.send()
                    }
                }
            if healthActive && healthService.authStatus == .shouldRequest {
                Button("Enable new Health data", systemImage: "heart.badge.plus") {
                    Task { _ = await healthService.authorise() }
                }
            }
            if healthActive {
                NavigationLink("Nutrition sources") { HealthNutritionSourcesPage() }
                Button("Import weights from Health") { Task { await importWeights() } }
            }
            if let healthNote { Text(healthNote).foregroundStyle(.secondary) }
        } footer: {
            Text("Weigh-ins, meals, and finished workouts are written to Health.")
        }
        .task { await healthService.refreshAuthStatus() }
    }

    @ViewBuilder private var data: some View {
        Section {
            let exportItem = model.backupExportItem
            ShareLink("Export backup (JSON)", item: exportItem, preview: SharePreview(exportItem.filename))
            Toggle("Include daily health in JSON backup", isOn: Binding(
                get: { model.exportDailyHealth },
                set: { model.set("exportDailyHealth", $0 ? .bool(true) : nil) }
            ))
            NavigationLink("Performance report (PDF)") { ReportView() }
            NavigationLink("Export as spreadsheet (CSV)") { CSVExportView() }
            Button("Import backup", systemImage: "square.and.arrow.down") { importing = true }
        } footer: {
            Text("JSON is the Hexplate format. Daily health (sleep, HRV, resting HR) is excluded from JSON backups unless the toggle is on. A phone synced to a server gets it back on the next sync; without a server, only the last 7 days can be rebuilt from Apple Health. A copy is also kept automatically once a day (the last seven days).")
        }
    }

    // MARK: Rows

    private func row(_ title: LocalizedStringKey, _ icon: String, value: String? = nil) -> some View {
        LabeledContent {
            if let value { Text(value) }
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 29, height: 29)
                    .background(Theme.Surface.inset, in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private func page<Content: View>(_ title: LocalizedStringKey, _ icon: String, value: String? = nil,
                                     @ViewBuilder _ content: @escaping () -> Content) -> some View {
        NavigationLink {
            Form { content() }
                .keyboardDismissal()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            row(title, icon, value: value)
        }
    }

    // MARK: Rows bound to the document

    private static let effortOptions: [SettingsChoiceOption<String>] = [
        .init(value: "stop", title: "Effort tags", detail: "Tap Easy, Slowed, Limit, or Pain/Form after a set — no abstract numbers."),
        .init(value: "none", title: "Off", detail: "Log weight and reps only."),
        .init(value: "rir", title: "Reps in reserve", detail: "How many more reps you could have done (e.g. RIR 2 = 2 left in the tank)."),
        .init(value: "rpe", title: "RPE", detail: "How hard the set felt from 1 to 10 (e.g. RPE 8 ≈ 2 reps left)."),
    ]

    private static let nutritionPhaseOptions: [SettingsChoiceOption<AutoRegulation.NutritionPhaseOverride>] = [
        .init(value: .auto, title: "Auto", detail: "Detects your phase from recent weigh-ins (8+ days over 2+ weeks)."),
        .init(value: .deficit, title: "Deficit", detail: "Cutting / calorie deficit — stall deloads wait 1 extra session when load suggestions are on."),
        .init(value: .maintenance, title: "Maintenance", detail: "Holding body weight steady — standard progression rules."),
        .init(value: .surplus, title: "Surplus", detail: "Bulking / calorie surplus — standard progression rules."),
    ]

    private static let warmupAutoOptions: [SettingsChoiceOption<String>] = [
        .init(value: "off", title: "Off", detail: "Start directly with your working sets."),
        .init(value: "compounds", title: "Compound lifts", detail: "Adds lighter warm-up sets before multi-joint lifts like squats, presses and rows."),
        .init(value: "all", title: "All lifts", detail: "Adds lighter warm-up sets before every weighted exercise."),
    ]

    private static let progressionOptions: [SettingsChoiceOption<String>] = [
        .init(value: "linear", title: "Linear", detail: "Adds weight each session once you hit target reps. Best for beginners."),
        .init(value: "double", title: "Double", detail: "Increases reps across your rep range first, then adds weight and resets reps."),
        .init(value: "triple", title: "Triple", detail: "Increases reps to the top of your range, then adds a set, and adds weight once max sets and reps are hit."),
        .init(value: "greyskull", title: "Greyskull LP", detail: "Adds weight each session with an AMRAP final set; deloads 10% after stalls."),
        .init(value: "off", title: "Off", detail: "Uses your routine’s planned weight and reps without automatic increases."),
    ]

    private static let oneRmFormulaOptions: [SettingsChoiceOption<String>] = [
        .init(value: "epley", title: "Epley", detail: "Standard all-round estimate; works well across 2–10 reps."),
        .init(value: "brzycki", title: "Brzycki", detail: "Accurate for heavy sets of 1–10 reps; slightly conservative at higher reps."),
        .init(value: "weighted", title: "Weighted", detail: "Blends several formulas automatically based on your rep count."),
        .init(value: "wathan", title: "Wathan", detail: "Exponential curve that stays balanced across low and moderate rep ranges."),
        .init(value: "mayhew", title: "Mayhew", detail: "Exponential curve based on percentage of 1RM; similar to Wathan."),
        .init(value: "lombardi", title: "Lombardi", detail: "Power curve that reads slightly lower than Epley on high-rep sets."),
        .init(value: "lander", title: "Lander", detail: "Linear curve similar to Brzycki, best for moderate reps."),
        .init(value: "oconner", title: "O’Conner", detail: "Conservative linear estimate that avoids inflating high-rep numbers."),
    ]

    private func choiceRow(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        key: String,
        options: [SettingsChoiceOption<String>],
        fallback: String,
        footer: LocalizedStringKey? = nil
    ) -> some View {
        let raw = model.root[key]?.stringValue
        let selection = raw.flatMap { r in options.contains(where: { $0.value == r }) ? r : nil } ?? fallback
        return choiceRow(title: title, subtitle: subtitle, options: options, selection: selection, footer: footer) { next in
            model.set(key, next.isEmpty ? nil : .string(next))
        }
    }

    private func choiceRow<T: Hashable>(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        options: [SettingsChoiceOption<T>],
        selection: T,
        footer: LocalizedStringKey? = nil,
        onSelect: @escaping (T) -> Void
    ) -> some View {
        let currentTitle = options.first(where: { $0.value == selection })?.title ?? options.first?.title ?? ""
        return NavigationLink {
            SettingsChoicePage(title: title, options: options, selection: selection, footer: footer, onSelect: onSelect)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(Theme.Ink.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text(currentTitle)
                    .foregroundStyle(Theme.Ink.secondary)
                    .multilineTextAlignment(.trailing)
                    .layoutPriority(1)
            }
            .padding(.vertical, 1)
        }
    }

    @ViewBuilder
    private func picker<T: Hashable>(
        _ title: LocalizedStringKey,
        _ key: String,
        _ options: [(T, String)],
        fallback: T,
        zeroIsNil: Bool = false,
        subtitle: LocalizedStringKey? = nil
    ) -> some View {
        let has = { (v: T) in options.contains { $0.0 == v } }
        let binding = Binding<T>(
            get: {
                let v = model.root[key]
                if let s = v?.stringValue as? T, has(s) { return s }
                if let n = v?.numberValue.map(Int.init) as? T, has(n) { return n }
                return fallback
            },
            set: { value in
                if let s = value as? String { model.set(key, s.isEmpty ? nil : .string(s)) }
                if let n = value as? Int { model.set(key, zeroIsNil && n == 0 ? nil : .number(Double(n))) }
            }
        )
        if let subtitle {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(Theme.Ink.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.Ink.secondary)
                }
                Spacer(minLength: 8)
                Picker(title, selection: binding) {
                    ForEach(options, id: \.0) { Text(LocalizedStringKey($0.1)).tag($0.0) }
                }
                .labelsHidden()
                .tint(Theme.Ink.secondary)
                .layoutPriority(1)
            }
            .padding(.vertical, 1)
        } else {
            Picker(title, selection: binding) {
                ForEach(options, id: \.0) { Text(LocalizedStringKey($0.1)).tag($0.0) }
            }
        }
    }

    private func stepper(
        _ title: LocalizedStringKey,
        _ key: String,
        fallback: Double,
        range: ClosedRange<Double>,
        step: Double,
        subtitle: LocalizedStringKey? = nil
    ) -> some View {
        let value = model.root[key]?.numberValue ?? fallback
        return Stepper(value: Binding(get: { value }, set: { model.set(key, .number($0)) }), in: range, step: step) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .foregroundStyle(Theme.Ink.primary)
                    Spacer(minLength: 4)
                    Text(Format.seconds(value))
                        .foregroundStyle(Theme.Ink.secondary)
                        .monospacedDigit()
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func numberRow(_ title: LocalizedStringKey, _ key: String, decimals: Int) -> some View {
        LabeledContent(title) {
            NumberText(value: model.root[key]?.numberValue) { model.set(key, $0.map(JSONValue.number)) }
        }
    }

    private func importWeights() async {
        let unit = model.settings.unit
        let samples = await healthService.readWeights(unit: unit)
        let have = Set(BodyData.weights(model.root).map(\.day))
        let new = samples.filter { !have.contains(Day.iso($0.date)) }
        for s in new { model.logWeight(s.weight, on: Day.iso(s.date), fromHealth: true) }
        healthNote = new.isEmpty ? String(localized: "Nothing new in Health.") : new.count == 1 ? String(localized: "1 weigh-in added.") : String(localized: "\(new.count) weigh-ins added.")
    }
}

/// Include/exclude list of third-party Apple Health nutrition apps (device-local in UserDefaults).
struct HealthNutritionSourcesPage: View {
    @Environment(HealthService.self) private var health

    var body: some View {
        Form {
            Section {
                if health.availableSources.isEmpty {
                    Text("No other apps have written nutrition data to Apple Health yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(health.availableSources) { source in
                        Toggle(source.name, isOn: Binding(
                            get: { !health.excludedSourceIds.contains(source.id) },
                            set: { included in
                                if included {
                                    health.excludedSourceIds.remove(source.id)
                                } else {
                                    health.excludedSourceIds.insert(source.id)
                                }
                            }
                        ))
                    }
                }
            } footer: {
                Text("Choose which third-party apps count toward your daily nutrition totals. Turn off any app that mirrors Hexplate meals back into Apple Health.")
            }
        }
        .navigationTitle("Nutrition sources")
        .navigationBarTitleDisplayMode(.inline)
        .task { await health.loadNutritionSources() }
    }
}

/// "Export as spreadsheet (CSV)": a stretch of days, then the workouts
/// (one row per set) or body weight and measurements (one row per day) as a file to share.
private struct CSVExportView: View {
    @Environment(AppModel.self) private var model
    @State private var range = "all"
    @State private var from = Calendar.current.date(byAdding: .day, value: -27, to: .now) ?? .now
    @State private var to = Date.now
    @State private var files: (workouts: URL?, body: URL?) = (nil, nil)

    /// All days, or a stretch picked the way the report picks it (Report.range).
    private var bounds: (from: String?, to: String?) {
        guard range != "all" else { return (nil, nil) }
        let r = Report.range(range, from: Day.iso(from), to: Day.iso(to), today: model.today)
        return (r.from, r.to)
    }

    var body: some View {
        let (a, b) = bounds
        let n = Export.counts(model.root, catalog: model.catalog, from: a, to: b)
        Form {
            Section {
                Picker("Days", selection: $range) {
                    Text("All").tag("all")
                    Text("3 months").tag("3m")
                    Text("4 weeks").tag("4w")
                    Text("Custom").tag("custom")
                }
                .pickerStyle(.segmented)
                if range == "custom" {
                    DatePicker("From", selection: $from, in: ...to, displayedComponents: .date)
                    DatePicker("To", selection: $to, in: from...Date.now, displayedComponents: .date)
                }
            } footer: {
                Text("One row per set, for Excel, Sheets, your coach or another app.")
            }
            Section {
                if let url = files.workouts { ShareLink("Workouts (CSV)", item: url) }
            } footer: {
                Text("\(n.workouts) workouts · \(n.sets) sets")
            }
            Section {
                if let url = files.body { ShareLink("Body weight & measurements (CSV)", item: url) }
            } footer: {
                Text("\(n.weighIns) weigh-ins · \(n.measurements) measurements")
            }
        }
        .navigationTitle("Export as spreadsheet (CSV)")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(a ?? "")-\(b ?? "")-\(model.root.count)") {
            files = (model.csvFile("workouts", Export.workoutsCSV(model.root, catalog: model.catalog, from: a, to: b)),
                     model.csvFile("body", Export.bodyCSV(model.root, from: a, to: b)))
        }
    }
}

/// The workout-day reminder and the missed-workout nudge (ReminderSync), kept in the synced profile
/// as `reminder = {on, time, tz, nudge, tone}`.
struct ReminderSection: View {
    @Environment(AppModel.self) private var model

    private var r: [String: JSONValue] { model.root["reminder"]?.object ?? [:] }
    private func set(_ key: String, _ v: JSONValue) {
        model.change { s in
            var r = s["reminder"]?.object ?? ["on": .bool(false), "time": .string("08:00"), "nudge": .bool(false), "tone": .string("friendly")]
            r[key] = v
            r["tz"] = .string(TimeZone.current.identifier)
            s["reminder"] = .object(r)
        }
    }
    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { Reminders.truthy(r[key]) }, set: { set(key, .bool($0)) })
    }
    private var time: Binding<Date> {
        Binding(get: {
            let p = (r["time"]?.stringValue ?? "08:00").split(separator: ":").compactMap { Int($0) }
            return Calendar.current.date(from: DateComponents(hour: p.first ?? 8, minute: p.count > 1 ? p[1] : 0)) ?? .now
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            set("time", .string(String(format: "%02d:%02d", c.hour ?? 8, c.minute ?? 0)))
        })
    }

    var body: some View {
        Section {
            Toggle("Workout day reminder", isOn: Binding(get: { Reminders.truthy(r["on"]) }, set: { on in
                set("on", .bool(on))
                if on { ReminderSync.sync(model, ask: true) }
            }))
            if Reminders.truthy(r["on"]) {
                DatePicker("Reminder time", selection: time, displayedComponents: .hourAndMinute)
                Toggle("Nudge me when I skip a planned workout", isOn: flag("nudge"))
                if Reminders.truthy(r["nudge"]) {
                    Picker("Nudge tone", selection: Binding(get: { Reminders.tone(r) }, set: { set("tone", .string($0)) })) {
                        Text("Friendly").tag("friendly")
                        Text("Guilt trip").tag("guilt")
                        Text("Drill sergeant").tag("drill")
                    }
                }
            }
            if model.root["modules"]?.object?["motivation"] != .bool(false) {
                Toggle("Your year in Hexplate", isOn: Binding(get: { Wrapped.notifyOn(model.root) }, set: { model.set("wrappedNotify", .bool($0)) }))
            }
        } footer: {
            if Reminders.truthy(r["on"]) {
                Text("Reminds you at this time on days that have a routine planned.")
                    + (Reminders.truthy(r["nudge"]) ? Text(verbatim: " ") + Text("One nudge in the evening of a planned day with nothing logged, between 20:00 and 21:30. After 3 missed days in a row it goes quiet until your next workout.") : Text(verbatim: ""))
            }
            Text("One notification on 1 December when your year is ready.")
        }
    }
}

/// The paired Hexplate server (ServerSync).
struct ServerSection: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var code = ""
    @State private var busy = false

    var body: some View {
        @Bindable var sync = ServerSync.shared
        Section {
            if sync.paired {
                LabeledContent("Server", value: sync.host)
                if !sync.status.isEmpty {
                    LabeledContent("Last check") {
                        VStack(alignment: .trailing) {
                            Text(sync.status)
                            if let at = sync.lastCheck { Text(at, style: .relative).foregroundStyle(.secondary) }
                        }
                        .multilineTextAlignment(.trailing)
                    }
                }
                if sync.motionWaiting > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Motion files waiting", value: "\(sync.motionWaiting)")
                        Text("Watch recordings leave this phone once the server has saved and backed them up.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $sync.writes) {
                    Text("Write sync changes")
                    Text("Off runs dry-run checks only and writes sync-log.txt without changing synced data.")
                }
                Toggle(isOn: $sync.uploadMealPhotos) {
                    Text("Upload meal photos to server")
                    Text("Includes saved meal photos in server backups and the web dashboard.")
                }
                .onChange(of: sync.uploadMealPhotos) { _, on in
                    if on && sync.writes { sync.run(model) }
                }
                Button("Sync now") { Task { busy = true; await sync.run(model)?.value; busy = false } }
                    .disabled(busy)
                Button("Disconnect", role: .destructive) { sync.disconnect() }
            } else {
                TextField("Server address", text: $address)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Pairing code", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                Button("Connect") { Task { busy = true; await sync.pair(address: address, code: code, model: model); busy = false } }
                    .disabled(busy || address.isEmpty || code.isEmpty)
                if !sync.status.isEmpty { Text(sync.status).foregroundStyle(.secondary) }
            }
        } footer: {
            if sync.paired {
                Text("Watch motion files are always uploaded to your server regardless of sync write mode.")
            } else {
                Text("On the computer, open Hexplate, then Settings → Pair a phone, and enter the code it shows.")
            }
        }
    }
}

/// A number typed in place; empty clears it.
private struct NumberText: View {
    let value: Double?
    let commit: (Double?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("–", text: $text)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .onAppear { text = value.map { Format.number($0) } ?? "" }
            .onChange(of: focused) {
                guard !focused else { return }
                let v = Double(text.replacingOccurrences(of: ",", with: "."))
                if v != value { commit(v) }
            }
    }
}

/// Which plates go on each side of the bar.
struct PlateCalculator: View {
    @Environment(AppModel.self) private var model
    @State private var target = ""
    @State private var bar: Double = 20

    var body: some View {
        let unit = model.settings.unit
        let total = Double(target.replacingOccurrences(of: ",", with: ".")) ?? 0
        let perSide = max(0, (total - bar) / 2)
        let inv = Plates.inventory(model.root)
        let result = Plates.stack(perSide, inv)
        Form {
            Section {
                LabeledContent("Weight (\(unit))") {
                    TextField("–", text: $target).keyboardType(.decimalPad).multilineTextAlignment(.trailing).font(.title3.monospacedDigit())
                }
                Picker("Bar", selection: $bar) {
                    // Your barbell first (Equipment → Your bars), then the usual others.
                    ForEach(Array(Set([Equipment.barWeight(model.root, "barbell")] + (unit == "lb" ? [45.0, 35, 0] : [20.0, 15, 10, 0]))).sorted(by: >), id: \.self) {
                        Text($0 == 0 ? "No bar" : "\(Format.number($0)) \(unit)").tag($0)
                    }
                }
            }
            if total > 0 {
                Section {
                    if result.plates.isEmpty {
                        Text(total <= bar ? "Just the bar." : "No plates fit.").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(Dictionary(grouping: result.plates, by: { $0 }).sorted { $0.key > $1.key }), id: \.key) { w, list in
                            LabeledContent("\(Format.number(w, decimals: 2)) \(unit)", value: "× \(list.count)")
                        }
                    }
                    if result.missing > 0.001 {
                        Text("\(Format.number(result.missing * 2, decimals: 2)) \(unit) short with your plates.").foregroundStyle(.orange)
                    }
                } header: {
                    Text("Each side")
                }
            }
        }
        .keyboardDismissal()
        .navigationTitle("Plate calculator")
        .onAppear { bar = Equipment.barWeight(model.root, "barbell") }
    }
}
