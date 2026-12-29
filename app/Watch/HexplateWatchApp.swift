import HealthKit
import SwiftUI
import WatchKit
import WidgetKit

/*
 * Hexplate on the Apple Watch, laid out like the watch's own apps: one primary action per screen
 * as a big round button in the middle, secondary actions small at the edges, the Digital Crown as
 * the obvious value control, black background, flat hairline panels, the accent on the primary
 * action, the progress rail and the bar beside what is up next.
 *
 *   start   today's workout as one big Start, the other routines in a short list below
 *   3-2-1   with Apple Health on, a countdown before it starts (the heart-rate sensor warms up)
 *   set     weight × reps in big numerals, the round Done, the set strip; the crown turns
 *           the reps (or the weight, after a tap on it), marked by the crown symbol under it
 *           and, when the profile rates effort, RPE or RIR in a small disc beside Done
 *   rest    a compact inline rest strip on the set page and exercise list (+15 s and Skip), so the
 *           crown and tiles stay usable to edit the next set during rest
 *   hold    a timed set: the seconds on the crown, Start, then a ring counting down, Stop
 *   finish  after the last exercise, one round button
 *   summary the workout at its end: time, sets, volume, heart rate, calories, records; Done
 * Exercises are vertical pages (swipe), with the system's page indicator. Each kind of set has its
 * own look: a warm-up is yellow and says so, a per-side set says Left or Right, a bodyweight set
 * shows the reps (and added weight, when there is some), a superset says so and goes in turns.
 *
 * Battery: nothing ticks while nothing runs (no timers at the start screen), the animation and the
 * rest ring slow down or stop with the wrist down (Always On), the heart rate redraws at most every
 * few seconds (WorkoutManager), and each animation is decoded once when it arrives.
 */
@main
struct HexplateWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchAppDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(delegate.store)
                .tint(Theme.accent)
                .background(Color.black)
                .modifier(DemoEnvironment())
        }
    }
}

/// Owns the session, so HealthKit's launch for a workout started on the iPhone (WatchBridgePlugin
/// openOnWatch → startWatchApp) reaches it even before the first view is drawn.
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    let store = SessionStore()

    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        store.openedForWorkout(workoutConfiguration.activityType)
    }

    /// Relaunched after being killed mid-workout: the Apple Health session watchOS kept running.
    func handleActiveWorkoutRecovery() {
        store.health.recover(workoutId: store.state.workout?.id)
    }
}

/// CI's screenshots: the largest text size, or the screen as in Always On, when asked for.
struct DemoEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        if SessionStore.demoAX {
            content.environment(\.dynamicTypeSize, .accessibility5)
        } else if SessionStore.demoAOD {
            content.environment(\.isLuminanceReduced, true)
        } else {
            content
        }
    }
}

enum Theme {
    /// The accent the phone sends for the watch (`settings.accent`, the Dark shade of a swatch checked
    /// against black ink); burnt copper, the default, until one comes. Kept here across launches.
    static let accentKey = "accentHex"
    static var accent: Color {
        guard let hex = UserDefaults.standard.string(forKey: accentKey), hex.count == 7, hex.hasPrefix("#"),
              let v = UInt32(hex.dropFirst(), radix: 16) else { return copper }
        return Color(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    static let copper = Color(red: 0xF0 / 255, green: 0x8C / 255, blue: 0x4B / 255)
    /// Ink drawn on the accent surface.
    static let ink = Color.black
    /*
     * Semantic status colors (one meaning each across iPhone and Apple Watch):
     *   accent  Burnt Copper  primary action and what is up next
     *   yellow                warm-up set
     *   green                 heart rate ready to end rest
     *   purple                personal record
     *   magenta               superset
     *   red                   rest overrun, heart rate, live recording
     * Warnings (auto-end, fatigue) are white with their own shape or symbol: orange would read as
     * the accent.
     */
    static let warmup = Color(red: 1, green: 0xd6 / 255, blue: 0x0a / 255)
    static let record = Color(red: 0xbf / 255, green: 0x5a / 255, blue: 0xf2 / 255)
    static let superset = Color(red: 1, green: 0x4f / 255, blue: 0xd8 / 255)
    /// Matte graphite panels on black; the focused or up-next one is a step lighter.
    static let surfaceInactive = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x17 / 255)
    static let surfaceActive = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x21 / 255)
    static let hairline = Color.white.opacity(0.10)
    static let hairlineHighContrast = Color.white.opacity(0.26)
    static let focusRim = accent.opacity(0.95)
    static let dim = Color.white.opacity(0.14)
    /// Minimum tap target dimension.
    static let tap: CGFloat = 44
    static let corner: CGFloat = 10
}

/// A flat panel framed by a hairline. `active` is a step lighter, `bar` marks what is up next.
struct Panel: ViewModifier {
    var active = false
    var bar = false
    var border: Color? = nil
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        let line = border ?? (contrast == .increased ? Theme.hairlineHighContrast : Theme.hairline)
        content
            .background(shape.fill(active ? Theme.surfaceActive : Theme.surfaceInactive))
            .overlay(shape.strokeBorder(line, lineWidth: contrast == .increased ? 1 : 0.5).allowsHitTesting(false))
            .sideBar(bar)
    }
}

extension View {
    /// The accent at the leading edge: the mark of what the crown turns or what comes next.
    func sideBar(_ on: Bool) -> some View {
        overlay(alignment: .leading) {
            if on {
                Capsule().fill(Theme.accent).frame(width: 3).padding(.vertical, 6).padding(.leading, 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// The workout's sets done, as a rail along the top of a screen.
struct SetRail: View {
    let done: Int
    let total: Int

    var body: some View {
        GeometryReader { g in
            Rectangle().fill(Theme.dim)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.accent).frame(width: g.size.width * CGFloat(done) / CGFloat(max(1, total)))
                }
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityLabel(Text("\(done) of \(total) sets"))
    }
}

/// Liquid Glass behind a round control, the functional layer only (never a tile or a list
/// row). Before watchOS 26, and with the wrist down (Always On), the plain `fallback` disc as before.
struct GlassDisc: ViewModifier {
    var tint: Color? = nil
    var fallback: Color = Theme.dim
    @Environment(\.isLuminanceReduced) private var dimmed

    func body(content: Content) -> some View {
        if #available(watchOS 26.0, *), !dimmed {
            content.glassEffect(.regular.tint(tint).interactive(), in: Circle())
        } else {
            content.background(Circle().fill(fallback))
        }
    }
}

/// The summary's one closing action: prominent glass from watchOS 26, the default button before
/// it and with the wrist down (Always On).
struct GlassProminentButton: ViewModifier {
    @Environment(\.isLuminanceReduced) private var dimmed

    func body(content: Content) -> some View {
        if #available(watchOS 26.0, *), !dimmed {
            content.buttonStyle(.glassProminent)
        } else {
            content
        }
    }
}

func formatNumber(_ v: Double) -> String {
    v.rounded() == v ? String(Int(v)) : String(format: (v * 10).rounded() == v * 10 ? "%.1f" : "%.2f", v)
}

struct RootView: View {
    @EnvironmentObject var store: SessionStore
    @State private var workoutTab = 0

    var body: some View {
        Group {
            if store.rateWorkout != nil {
                EffortRatingView()
            } else if store.askRir != nil {
                RirView()
            } else if store.weighInFor != nil {
                WeighInView()
            } else if let summary = store.summary {
                SummaryView(summary: summary)
            } else if store.workout == nil, let from = store.countdownFrom {
                CountdownView(from: from)
            } else if store.workout == nil {
                IdleView()
            } else {
                TabView(selection: $workoutTab) {
                    ZStack {
                        if let from = store.holdCountFrom {
                            CountdownView(from: from, label: Text("Start hold"), start: { store.startHold(auto: true) }, cancel: { store.stopHoldCount() })
                        } else if let end = store.holdEndsAt {
                            HoldView(end: end)
                        } else {
                            ExercisePager(isActiveTab: workoutTab == 0)
                        }
                    }
                    .tag(0)

                    NowPlayingView()
                        .tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .onAppear { workoutTab = SessionStore.demoScreen == "nowplaying" ? 1 : 0 }
            }
        }
        // The app's language, as the phone sends it, not the watch's own (SwiftUI looks every
        // Text's words up by this locale).
        .environment(\.locale, store.locale)
        // The phone's accent for the watch: a new one shows without a relaunch.
        .tint(Theme.accent)
        // No set for 20 minutes. Never a finish in one tap: "Finish workout" goes to the Finish page.
        .alert(Text("All done?"), isPresented: $store.askDone) {
            Button("Continue workout", role: .cancel) { store.keepGoing() }
            Button("Finish workout") {
                store.keepGoing()
                workoutTab = 0
                store.open(entry: store.workout?.entries.count ?? 0)
            }
        }
        // Any touch: the rest-over alarm was noticed (it would tap once more otherwise).
        // Auto-end cancellation only applies while interacting with the workout page, not Now Playing.
        .simultaneousGesture(TapGesture().onEnded {
            store.ackRestOver()
            if workoutTab == 0 { store.cancelAutoEnd() }
        })
        // The complication's Start: today's workout, when none runs yet.
        .onOpenURL { url in
            guard url.scheme == "hexplate-watch" else { return }
            if url.host == "start", store.workout == nil, let today = store.ready?.today { store.start(today) }
        }
        .onChange(of: store.widgetState) { state in
            guard !store.isDemo else { return }
            state.write()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}

/// A word in a small framed label: "Warm-up", "Left", "Superset".
struct Tag: View {
    let text: Text
    let color: Color
    var horizontalPadding: CGFloat = 7

    var body: some View {
        text
            .font(.system(.caption2).weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.45), lineWidth: 0.5))
    }
}

/// The phone is out of reach and events wait on the watch: a small sign, said in words to VoiceOver.
struct OfflineSign: View {
    @EnvironmentObject var store: SessionStore

    var body: some View {
        if store.offline {
            Image(systemName: "iphone.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Saved on the watch, syncs later"))
        }
    }
}

/* ---------- a big round primary button ---------- */

struct RoundButton: View {
    let systemImage: String
    let label: Text
    var size: CGFloat = 76
    /// The label under the button, said in words (on by default: "Done" under the check).
    var caption = true
    /// The Apple Watch double tap presses this button (it must sit on the Button itself).
    var doubleTap = false
    let action: () -> Void
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(spacing: 3) {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(dimmed ? Theme.accent : Theme.ink)
                    .frame(width: size, height: size)
                    .modifier(GlassDisc(tint: Theme.accent, fallback: dimmed ? Color.clear : Theme.accent))
                    .overlay(Circle().stroke(Theme.accent, lineWidth: dimmed ? 2 : 0))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .primaryDoubleTap(doubleTap)
            // The word under it in the accent too, so Done reads as the one thing to press.
            if caption { label.font(.caption2.weight(.semibold)).foregroundStyle(dimmed ? Color.secondary : Theme.accent).lineLimit(1) }
        }
    }
}

extension View {
    /// A row of corner buttons on a page that reaches the bottom edge: nudged inwards so the
    /// display's round corners do not trim the discs. The page's layout stays as it is.
    func clearOfCorners() -> some View { padding(.horizontal, 10).offset(y: -8) }
}

/// A small round secondary button at an edge: an SF Symbol on a dim disc, a 44 pt target.
struct EdgeButton: View {
    let systemImage: String
    let label: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Theme.tap, height: Theme.tap)
                .modifier(GlassDisc())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Water Lock, as Apple's Workout has it: the screen and the crown's press stop doing anything
/// (a sleeve or a bent wrist no longer leaves the workout or taps Done); turning the crown unlocks.
/// watchOS allows it only while a workout session runs, so without Apple Health there is none.
struct LockButton: View {
    @ObservedObject var health: WorkoutManager

    var body: some View {
        if health.running {
            EdgeButton(systemImage: "drop.fill", label: Text("Lock")) { WKInterfaceDevice.current().enableWaterLock() }
        }
    }
}

/// The 3-2-1 before a workout started here: big numbers in a ring that empties once. A tap
/// starts at once; the small button cancels (nothing starts, nothing is logged).
struct CountdownView: View {
    @EnvironmentObject var store: SessionStore
    let from: Date
    /// The same 3-2-1 before a hold that starts by itself (the phone's setting): its own words and actions.
    var label: Text? = nil
    var start: (() -> Void)? = nil
    var cancel: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 2) {
            TimelineView(.periodic(from: from, by: 1)) { ctx in
                let n = max(1, Countdown.number(at: ctx.date.timeIntervalSince(from)))
                Button { if let start = start { start() } else { store.startNow() } } label: {
                    ZStack {
                        CountdownRing(start: from, end: from.addingTimeInterval(Double(Countdown.seconds)))
                        Text(verbatim: "\(n)")
                            .font(.system(size: 64, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label ?? Text("Start workout"))
                .accessibilityValue(Text(verbatim: "\(n)"))
            }
            .padding(.horizontal, 6)
            HStack {
                EdgeButton(systemImage: "xmark", label: Text("Cancel")) { if let cancel = cancel { cancel() } else { store.cancelCountdown() } }
                Spacer()
            }
            .clearOfCorners()
        }
        .ignoresSafeArea(edges: .bottom)
    }
}

/* ---------- no workout: start one ---------- */

struct IdleView: View {
    @EnvironmentObject var store: SessionStore
    @State private var debug = false

    var body: some View {
        content
            // Hidden: a long press shows what arrived from the phone (animations, sync, heart rate).
            .onLongPressGesture(minimumDuration: 2) { debug = true }
            .sheet(isPresented: $debug) { DebugView() }
    }

    @ViewBuilder private var content: some View {
        if let ready = store.ready, ready.today != nil || !ready.others.isEmpty {
            ScrollView {
                VStack(spacing: 10) {
                    if let today = ready.today {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Today")
                                .font(.system(.caption2).weight(.semibold))
                                .foregroundStyle(Theme.accent)
                            Text(today.name)
                                .font(.system(.headline).weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.7)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(Panel(bar: true))
                        .accessibilityElement(children: .combine)

                        RoundButton(systemImage: "play.fill", label: Text("Start workout")) { store.start(today) }
                    }
                    if !ready.others.isEmpty {
                        VStack(spacing: 5) {
                            ForEach(Array(ready.others.enumerated()), id: \.offset) { pair in
                                Button { store.start(pair.element) } label: {
                                    HStack {
                                        Text(pair.element.name)
                                            .font(.system(.body).weight(.medium))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                        Spacer(minLength: 4)
                                        Image(systemName: "play.fill")
                                            .font(.caption2)
                                            .foregroundStyle(Theme.accent)
                                            .accessibilityHidden(true)
                                    }
                                    .frame(minHeight: Theme.tap)
                                    .padding(.horizontal, 12)
                                    .modifier(Panel())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 4)
            }
        } else {
            // Nothing from the phone yet (it sends only while Hexplate runs there): say so, rather
            // than a "no workout" that reads as if the two were in touch.
            let fresh = !store.heardFromPhone && store.ready == nil
            VStack(spacing: 10) {
                HexplateLogo()
                    .fill(Theme.accent)
                    .frame(width: 60, height: 30)
                    .accessibilityHidden(true)
                Text(fresh ? LocalizedStringKey("Not synced yet") : LocalizedStringKey("No workout running"))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(fresh ? LocalizedStringKey("Open Hexplate on your iPhone once and your routines show up here.")
                     : LocalizedStringKey("Start one on your iPhone and it shows up here."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 8)
        }
    }
}

/* ---------- the exercises, one per page ---------- */

/// The workout is a list of its exercises; a tap opens one. On
/// its page the crown turns the numbers and never moves to another exercise.
struct ExercisePager: View {
    @EnvironmentObject var store: SessionStore
    var isActiveTab = true

    var body: some View {
        let count = store.workout?.entries.count ?? 0
        Group {
            if store.browsing {
                ExerciseList()
            } else if store.entryIndex >= count {
                FinishPage()
            } else {
                // A page of its own per exercise: key on index + id so replace/delete resets state.
                let entryId = store.workout?.entries[store.entryIndex].id ?? ""
                ExercisePage(index: store.entryIndex, isActiveTab: isActiveTab).id("\(store.entryIndex)-\(entryId)")
            }
        }
        // Another workout: its list first.
        .onChange(of: store.workout?.id) { _ in if !store.isDemo { store.browsing = true } }
    }
}

/// The list's title: the workout's name, how far through it is under it, and the rail.
struct ListHeader: View {
    let name: String
    let done: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: name)
                .font(.system(.title3).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if total > 0 {
                Text("\(done) of \(total) sets").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                SetRail(done: done, total: total).padding(.top, 3).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }
}

/// An exercise's sets as a thin ring: empty, part way round, or full with a check.
struct ProgressDisc: View {
    let done: Int
    let total: Int

    var body: some View {
        ZStack {
            if total > 0, done == total {
                Circle().fill(Theme.accent)
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink)
            } else {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: total > 0 ? CGFloat(done) / CGFloat(total) : 0)
                    .stroke(Theme.accent, lineWidth: 2.5)
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

/// The workout's exercises with their sets done, the one up next marked; Finish at the end.
struct ExerciseList: View {
    @EnvironmentObject var store: SessionStore

    var body: some View {
        let entries = store.workout?.entries ?? []
        // Plain buttons in a ScrollView, not a List: on the watch a List row swallowed taps for
        // seconds under RootView's tap gesture (the user, 2026-11-11), Finish did nothing at all.
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 5) {
                    ListHeader(name: store.workout?.name ?? "", done: store.progress.done, total: store.progress.total)
                    if let end = store.restEndsAt, end > Date() {
                        RestStrip(end: end, inList: true)
                    }
                    ForEach(Array(entries.enumerated()), id: \.offset) { pair in
                        let total = pair.element.sets.count
                        let done = pair.element.sets.filter { $0.done }.count
                        let all = done == total
                        // The exercise up next: a lighter row with the accent at its edge.
                        let up = pair.offset == store.entryIndex && !all
                        Button { store.open(entry: pair.offset) } label: {
                            HStack(spacing: 8) {
                                ProgressDisc(done: done, total: total)
                                Text(pair.element.name)
                                    .font(.system(.body).weight(up ? .semibold : .medium))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.8)
                                    .multilineTextAlignment(.leading)
                                    .foregroundStyle(all ? Color.secondary : Color.white)
                                Spacer(minLength: 2)
                                Text(verbatim: "\(done)/\(total)")
                                    .font(.system(.caption2).monospacedDigit())
                                    .foregroundStyle(up ? Theme.accent : Color.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: Theme.tap)
                            .modifier(Panel(active: up, bar: up))
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(Text("\(done) of \(total) sets"))
                        }
                        .buttonStyle(.plain)
                        .id(pair.offset)
                    }
                    Button { store.open(entry: entries.count) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "flag.checkered").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 22, height: 22).accessibilityHidden(true)
                            Text("Finish workout").font(.system(.body).weight(.medium))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: Theme.tap)
                        .modifier(Panel())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            }
            .onAppear { reader.scrollTo(store.entryIndex, anchor: .center) }
        }
    }
}

extension View {
    /// The Apple Watch double tap (thumb and finger, watchOS 11, Series 9 and later) presses
    /// this button: Start set and Done without the other hand.
    @ViewBuilder func primaryDoubleTap(_ on: Bool = true) -> some View {
        if on, #available(watchOS 11.0, *) { self.handGestureShortcut(.primaryAction) } else { self }
    }
}

/// The weight's step on the watch: 0.5 kg (1 lb) on the crown and on − and +, fine enough
/// for any cable stack (3.5, 6.5, 8.5 kg).
func weightStep(_ unit: String) -> Double { unit == "lb" ? 1 : 0.5 }

/// − or +, a round button beside a number or beside Done.
struct StepButton: View {
    let symbol: String
    let label: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .modifier(GlassDisc())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/*
 * A number the Digital Crown turns right on the exercise page: the tile in focus has the
 * accent bar at its edge, a tap hands the crown to the other one. The crown counts steps in `raw`, which
 * SwiftUI moves smoothly between two; the value only ever takes a whole step, so no 5.1 shows on
 * the way from 5 to 6.
 */
struct CrownTile<Field: Hashable>: View {
    @Binding var value: Double
    let step: Double
    let upper: Double
    let unit: String?
    let label: Text
    var tint: Color = .white
    var large = false
    let field: Field
    let focus: FocusState<Field?>.Binding
    @State private var raw: Double = 0
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var largeSize: CGFloat = 42
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.colorSchemeContrast) private var contrast
    // ponytail: how far the crown turns per step is a guess until the user has felt it (.low: the
    // most turning per step, as upstream's reps editor).
    static var sensitivity: DigitalCrownRotationalSensitivity { .low }

    var body: some View {
        let on = focus.wrappedValue == field && !dimmed
        let tileShape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        let fill: Color = dimmed ? .clear : (on ? Theme.surfaceActive : Theme.surfaceInactive)
        let borderColor: Color = if dimmed {
            Theme.dim
        } else if contrast == .increased {
            on ? Theme.focusRim : Theme.hairlineHighContrast
        } else {
            Theme.hairline
        }
        let borderWidth: CGFloat = (dimmed || contrast == .increased) ? 1 : 0.5

        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: formatNumber(value))
                    .font(.system(size: large ? largeSize : size, weight: .semibold).monospacedDigit())
                    // The digits roll up or down like a wheel as the number changes.
                    .contentTransition(.numericText(value: value))
                    .animation(.snappy(duration: 0.2), value: value)
                    .layoutPriority(1)  // shrink to fit before anything truncates
                if let u = unit {
                    Text(verbatim: u).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.35)  // four digits and a decimal fit on 42 mm at the largest size
            HStack(spacing: 2) {
                if on {
                    Image(systemName: "digitalcrown.arrow.clockwise.fill").font(.system(size: 8)).accessibilityHidden(true)
                }
                label.font(.system(size: 10, weight: on ? .semibold : .medium)).lineLimit(1)
            }
            .foregroundStyle(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .foregroundStyle(tint.opacity(dimmed ? 0.7 : (on ? 1 : 0.62)))
        .frame(maxWidth: .infinity, minHeight: Theme.tap)
        .padding(.vertical, 3)
        // Room for the bar, so the digits never run under it.
        .padding(.horizontal, 6)
        .background(tileShape.fill(fill))
        .overlay(tileShape.strokeBorder(borderColor, lineWidth: borderWidth).allowsHitTesting(false))
        .sideBar(on)
        .contentShape(Rectangle())
        .focusable()
        .focused(focus, equals: field)
        .digitalCrownRotation($raw, from: 0, through: upper / step, by: 1,
                              sensitivity: CrownTile.sensitivity, isContinuous: false, isHapticFeedbackEnabled: true)
        .onTapGesture { focus.wrappedValue = field }
        .onAppear { raw = value / step }
        // Only a whole step moves the value: one off the grid (16.25) stays until the crown turns.
        .onChange(of: raw) { r in if r.rounded() != (value / step).rounded() { value = r.rounded() * step } }
        .onChange(of: value) { v in if raw.rounded() != (v / step).rounded() { raw = v / step } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: unit.map { "\(formatNumber(value)) \($0)" } ?? formatNumber(value)))
        .accessibilityAdjustableAction { d in
            switch d {
            case .increment: value += step
            case .decrement: value = max(0, value - step)
            @unknown default: break
            }
        }
    }
}

/// What a tap on a number opens for editing.
enum EditField: String, Identifiable {
    case weight, reps, seconds, effort
    var id: String { rawValue }
}

/*
 * One exercise, one set up next. The numbers are two big tiles (weight, reps); a tap on one opens
 * it on a screen of its own, where the Digital Crown turns only that value, in the exercise's own
 * steps with a tap of the crown at each, and − and + do the same by hand. On this page the crown
 * belongs to the pages (the next exercise), as in Apple's Workout app.
 */
struct ExercisePage: View {
    @EnvironmentObject var store: SessionStore
    let index: Int
    var isActiveTab = true
    @State private var editing: EditField?
    @State private var confirmSkip = false
    @State private var showActions = false
    /// The number the crown turns: the weight first, a tap on Reps hands it over.
    @FocusState private var crown: CrownTarget?
    @State private var preferredCrown: CrownTarget?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var doneSizeScaled: CGFloat = 58
    /// Large enough to hit, small enough to leave room for the numbers at the largest text sizes.
    private var doneSize: CGFloat { min(doneSizeScaled, typeSize.isAccessibilitySize ? 56 : 66) }

    private var modalOpen: Bool { editing != nil || confirmSkip || showActions }

    private func restoreCrown(_ entry: Entry, current: Bool) {
        guard current, isActiveTab, editing == nil, !showActions else { return }
        crown = CrownTarget.resolved(recording: store.recordingSince != nil, isBodyweight: entry.isBodyweight, preferred: preferredCrown)
    }

    var body: some View {
        if let w = store.workout, w.entries.indices.contains(index) {
            let entry = w.entries[index]
            let si = store.setIndex(in: index)
            let current = index == store.entryIndex
            VStack(spacing: 0) {
                header(entry)
                    // In the gap below the name, adding little height: a full page (bodyweight on 42 mm)
                    // would otherwise be pushed up under the clock.
                    .overlay(alignment: .bottom) {
                        SetRail(done: store.progress.done, total: store.progress.total).offset(y: 3)
                    }
                Spacer(minLength: 5)
                if let si = si {
                    let row = entry.sets[si]
                    tags(entry, row)
                    if entry.isCardio {
                        Text("Log this one on your iPhone.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.7)
                    } else if entry.isTimed {
                        ValueTile(value: formatNumber(current ? store.seconds : (row.sec ?? 0)), unit: "s", label: Text("Hold"),
                                  tint: .white, large: true) { if current { editing = .seconds } }
                    } else {
                        numbers(entry, row, unit: entry.weightUnit(w.unit), current: current)
                    }
                    if current && store.fatigueWarned {
                        Tag(text: Text(Image(systemName: "exclamationmark.triangle.fill")) + Text(verbatim: " ") + Text("Slowing down"),
                            color: .white).padding(.bottom, 2)
                    }
                    if let end = store.restEndsAt, end > Date() {
                        RestStrip(end: end)
                    } else if let over = store.restOverSince {
                        // The rest ran out and the next set has not started: how long ago, in red.
                        (Text(verbatim: "-") + Text(timerInterval: over...Date.distantFuture, countsDown: false))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.red)
                            .padding(.top, 1)
                    } else if store.usesStopTags && store.state.settings.weeklyLimitExId == entry.id && si == entry.sets.lastIndex(where: { !$0.warmup }) {
                        Text("Weekly Limit check-in")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.top, 1)
                            .dynamicTypeSize(...DynamicTypeSize.large)
                    } else if store.show.showLast, let last = entry.last, !last.isEmpty {
                        Text("Last time: \(last)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.top, 1)
                            .dynamicTypeSize(...DynamicTypeSize.large)
                    }
                    if store.usesStopTags,
                       let tag = store.lastTagTarget,
                       tag.exId == entry.id,
                       store.recordingSince == nil {
                        EffortTagStrip(target: tag)
                            .padding(.top, 2)
                    }
                    Spacer(minLength: 2)
                    primaryButton(entry, current: current)
                    Spacer(minLength: 3)
                    SetDots(entry: entry, current: si, skipped: { store.isSkipped(entry.id, $0) }) { store.pick(set: $0, in: index) }
                } else {
                    if let end = store.restEndsAt, end > Date() {
                        RestStrip(end: end)
                            .padding(.bottom, 4)
                    }
                    if store.usesStopTags,
                       let tag = store.lastTagTarget,
                       tag.exId == entry.id {
                        EffortTagStrip(target: tag)
                            .padding(.bottom, 4)
                    }
                    let left = entry.sets.contains { !$0.done }
                    Image(systemName: left ? "forward.circle" : "checkmark.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(left ? LocalizedStringKey("Tap a dot to do a skipped set.") : LocalizedStringKey("All sets done"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 4)
                    SetDots(entry: entry, current: nil, skipped: { store.isSkipped(entry.id, $0) }) { store.pick(set: $0, in: index) }
                }
            }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            // The set's layout is fixed (numbers, Done, dots on one screen): text grows up to a size
            // that still fits on 41 mm; the start screen and the summary scroll and grow all the way.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
                if CardSwipe.opensActions(dx: value.translation.width, dy: value.translation.height, modalOpen: modalOpen) {
                    showActions = true
                }
            })
            .accessibilityAction(named: Text("Set options")) {
                if !modalOpen { showActions = true }
            }
            .onAppear {
                restoreCrown(entry, current: current)
                if current, SessionStore.demoScreen == "edit-weight" { editing = .weight }
                if current, SessionStore.demoScreen == "edit-reps" { editing = .reps }
                if current, let s = SessionStore.demoScreen,
                   ["actions", "actions-stop", "actions-offline", "actions-oldphone", "actions-clean", "exercise-info", "picker-add", "picker-replace"].contains(s) {
                    showActions = true
                }
            }
            .onChange(of: crown) { _, next in
                if let next, store.recordingSince == nil { preferredCrown = next }
            }
            // Returning from Now Playing: restore the preferred tile (or reps while counting).
            .task(id: isActiveTab) {
                guard current, isActiveTab, editing == nil, !showActions else { return }
                restoreCrown(entry, current: current)
                try? await Task.sleep(for: .milliseconds(250))
                restoreCrown(entry, current: current)
            }
            .onChange(of: editing == nil && !showActions) { _, closed in
                if closed { restoreCrown(entry, current: current) }
            }
            // Counting: the crown is on the reps, to put the count right without a tap first.
            // ponytail: a short wait, as focus set while the page appears (phone Start) is dropped.
            .task(id: store.recordingSince) {
                guard current, isActiveTab, store.recordingSince != nil else { return }
                try? await Task.sleep(for: .milliseconds(400))
                guard isActiveTab, store.recordingSince != nil, editing == nil, !showActions else { return }
                crown = .reps
            }
            .sheet(item: $editing) { field in
                ValueEditor(field: field, entry: entry, unit: entry.weightUnit(w.unit))
            }
            .sheet(isPresented: $showActions) {
                ExerciseActionsSheet(entryIndex: index, exId: entry.id)
            }
            .confirmationDialog(Text("Skip this set?"), isPresented: $confirmSkip) {
                Button("Skip set") { store.skipSet() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// Weight × reps as two tiles; a bodyweight set: the reps big, the added weight small.
    @ViewBuilder private func numbers(_ entry: Entry, _ row: SetRow, unit: String, current: Bool) -> some View {
        // Only the exercise up is on screen (ExercisePager), so the numbers are the store's.
        let weight = store.weight
        let tint = row.warmup ? Theme.warmup : Color.white
        if entry.isBodyweight {
            VStack(spacing: 3) {
                CrownTile(value: $store.reps, step: 1, upper: 200, unit: nil, label: repsLabel, tint: tint, large: true,
                          field: CrownTarget.reps, focus: $crown)
                Button { if current { editing = .weight } } label: {
                    Group {
                        if weight > 0 { Text(verbatim: "+\(formatNumber(weight)) \(unit)") } else { Text("Bodyweight") }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 22)
                    .background(Capsule().fill(Theme.dim))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(weight > 0 ? Text(verbatim: "+\(formatNumber(weight)) \(unit)") : Text("Bodyweight"))
                .accessibilityHint(Text("Tap to change it."))
            }
        } else {
            HStack(spacing: 6) {
                CrownTile(value: $store.weight, step: weightStep(unit), upper: unit == "lb" ? 1500 : 700, unit: unit,
                          label: Text("Weight"), tint: tint, field: CrownTarget.weight, focus: $crown)
                CrownTile(value: $store.reps, step: 1, upper: 200, unit: nil, label: repsLabel, tint: tint,
                          field: CrownTarget.reps, focus: $crown)
            }
        }
    }

    /// Under the reps: "Reps", or while the set is counted (the number runs up from 0) its goal.
    private var repsLabel: Text {
        guard let goal = store.repGoal else { return Text("Reps") }
        return Text("Goal") + Text(verbatim: " \(formatNumber(goal))")
    }

    @ViewBuilder private func header(_ entry: Entry) -> some View {
        HStack(alignment: .top, spacing: 6) {
            // Back to the list of exercises.
            Button { store.browsing = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
                    .modifier(GlassDisc())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Exercises"))
            if store.show.showClip, let clip = store.clips[entry.id] {
                ClipView(clip: clip, animating: index == store.entryIndex).frame(width: 30, height: 30)
            }
            Button { if !modalOpen { showActions = true } } label: {
                VStack(alignment: .leading, spacing: 0) {
                    (Text(entry.name)
                     + Text(verbatim: " ")
                     + Text(Image(systemName: "ellipsis.circle")).foregroundColor(.secondary))
                        .font(.system(.footnote).weight(.semibold))
                        // One line at the large sizes (shrunk to fit): two would push the page up into the clock.
                        .lineLimit(typeSize.isAccessibilitySize ? 1 : 2)
                        .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.6 : 0.8)
                        .fixedSize(horizontal: false, vertical: true)
                    WorkoutExtras()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Options"))
            .accessibilityAddTraits(.isButton)
            OfflineSign()
            if store.show.showHr { HeartRateBadge(health: store.health) }
        }
        // The top row sits just under the clock: it grows less than the numbers do.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// Warm-up, the side up next, superset, failure: what kind of set this is, above the numbers.
    @ViewBuilder private func tags(_ entry: Entry, _ row: SetRow) -> some View {
        let side = row.sideUp
        let superset = entry.group != nil
        let fail = row.failure == true && !row.warmup
        if row.warmup || side != nil || superset || fail {
            ViewThatFits(in: .horizontal) {
                tagRow(warmup: row.warmup, side: side, superset: superset, fail: fail, compactFailure: false, compactSuperset: false, tight: false)
                tagRow(warmup: row.warmup, side: side, superset: superset, fail: fail, compactFailure: false, compactSuperset: false, tight: true)
                if fail {
                    tagRow(warmup: row.warmup, side: side, superset: superset, fail: true, compactFailure: true, compactSuperset: false, tight: true)
                }
                if superset {
                    tagRow(warmup: row.warmup, side: side, superset: true, fail: fail, compactFailure: fail, compactSuperset: true, tight: true)
                }
            }
            .padding(.bottom, 2)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }

    private func tagRow(warmup: Bool, side: String?, superset: Bool, fail: Bool, compactFailure: Bool, compactSuperset: Bool, tight: Bool) -> some View {
        let pad: CGFloat = tight ? 4 : 7
        return HStack(spacing: tight ? 3 : 4) {
            if warmup { Tag(text: Text("Warm-up"), color: Theme.warmup, horizontalPadding: pad) }
            if side == "L" { Tag(text: Text("Left"), color: .white, horizontalPadding: pad) }
            if side == "R" { Tag(text: Text("Right"), color: .white, horizontalPadding: pad) }
            if superset {
                if compactSuperset {
                    Tag(text: Text(Image(systemName: "link")), color: Theme.superset, horizontalPadding: pad)
                        .accessibilityLabel(Text("Superset"))
                } else {
                    Tag(text: Text("Superset"), color: Theme.superset, horizontalPadding: pad)
                }
            }
            if fail {
                if compactFailure {
                    Tag(text: Text(Image(systemName: "gauge.with.dots.needle.100percent")), color: .white, horizontalPadding: pad)
                        .accessibilityLabel(Text("Failure"))
                } else {
                    Tag(text: Text("Failure"), color: .white, horizontalPadding: pad)
                }
            }
        }
    }

    /// Done in the middle; with a profile that rates effort, the RPE / RIR button at its left (the
    /// same room again on the right keeps Done centred under the numbers).
    @ViewBuilder private func primaryButton(_ entry: Entry, current: Bool) -> some View {
        if entry.isTimed || entry.isCardio {
            doneButton(entry, current: current)
        } else {
            // − and + for the number the crown is on, either side of Start set / Done.
            HStack(spacing: 8) {
                StepButton(symbol: "minus", label: Text("Less")) { nudge(-1, entry) }
                doneButton(entry, current: current)
                StepButton(symbol: "plus", label: Text("More")) { nudge(1, entry) }
            }
        }
    }

    private func nudge(_ d: Double, _ entry: Entry) {
        if (crown ?? (entry.isBodyweight ? .reps : .weight)) == .reps {
            store.reps = max(0, store.reps + d)
        } else {
            let s = weightStep(entry.weightUnit(store.unit))
            store.weight = max(0, ((store.weight + d * s) / s).rounded() * s)
        }
        WKInterfaceDevice.current().play(.click)
    }

    @ViewBuilder private func doneButton(_ entry: Entry, current: Bool) -> some View {
        Group {
            if entry.isTimed {
                RoundButton(systemImage: "play.fill", label: Text("Start hold"), size: doneSize,
                            caption: false) { store.startHold() }
            } else if current && store.countsSet(entry, store.setIndex(in: index)) && store.recordingSince == nil {
                // Rep counter: the sensor records only from Start set to Done (MotionRecorder).
                RoundButton(systemImage: "play.fill", label: Text("Start set"), size: doneSize,
                            caption: false, doubleTap: current && store.restEndsAt == nil && isActiveTab) { store.startSet() }
            } else {
                // At the accessibility sizes the word under the check goes (VoiceOver still says it):
                // the room it takes is what pushed the page up into the clock on 41 mm.
                RoundButton(systemImage: "checkmark", label: Text("Done"), size: doneSize,
                            caption: false, doubleTap: current && store.restEndsAt == nil && isActiveTab) { store.completeSet() }
                    // Auto-end (setting): the set ends when this ring has run out; a tap stops it.
                    .overlay {
                        if current, let at = store.autoEndAt {
                            CountdownRing(start: at.addingTimeInterval(-SessionStore.autoEndCountdown), end: at, color: .white)
                                .frame(width: doneSize + 10, height: doneSize + 10)
                                .allowsHitTesting(false)
                        }
                    }
                    // Recording: a red dot on the button.
                    .overlay(alignment: .topTrailing) {
                        if current && store.recordingSince != nil {
                            Circle().fill(Color.red).frame(width: 12, height: 12).accessibilityHidden(true)
                        }
                    }
            }
        }
        .disabled(!current)
        // A long press: skip this set instead (VoiceOver: an action of its own).
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.8).onEnded { _ in if current { confirmSkip = true } })
        .accessibilityAction(named: Text("Skip set")) { store.skipSet() }
    }
}

/// Action-list sheet opened from ExercisePage (tappable name header, VoiceOver action, or upward swipe).
/// Set options (Phase 3) and Exercise options (Phase 4) are phone-confirmed edits; Exercise info is read-only.
struct ExerciseActionsSheet: View {
    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let entryIndex: Int
    let exId: String

    private enum Route: String, Identifiable {
        case info, add, replace
        var id: String { rawValue }
    }

    @State private var route: Route?
    @State private var confirmDelete = false

    var body: some View {
        let entryIds = store.workout?.entries.map(\.id) ?? []
        Group {
            if let w = store.workout,
               let idx = (w.entries.indices.contains(entryIndex) && w.entries[entryIndex].id == exId)
                   ? entryIndex
                   : w.entries.firstIndex(where: { $0.id == exId }) {
                let entry = w.entries[idx]
                let si = store.setIndex(in: idx)
                let busy = store.pendingEditId != nil
                let enabled = store.canEditNow && !busy
                let recording = store.recordingSince != nil
                let hasLogged = entry.sets.contains(where: \.done) || SessionCore.hasPendingTicks(store.state, exId: exId)
                let allPicks = w.picks ?? []
                let replacePicks = SessionCore.sortedReplacePicks(allPicks, for: entry)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: entry.name)
                            .font(.system(.headline).weight(.semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Set options")
                                .font(.system(.caption2).weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)

                            if store.supportsEdits {
                                if !store.canEditNow {
                                    Label { Text("Needs your iPhone") } icon: { Image(systemName: "iphone.slash") }
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                actionRow(
                                    title: Text("Add set"),
                                    systemImage: "plus.circle",
                                    active: false,
                                    busy: busy,
                                    disabled: !enabled || entry.sets.isEmpty
                                ) {
                                    store.sendEdit(op: "addSet", entryIdx: idx, exId: exId)
                                }
                                if store.usesStopTags {
                                    // Single control for Limit/Failure in stop mode (chips on ExercisePage);
                                    // Pain / Form targets only the last completed working set (offline FIFO outbox).
                                    let lastDone = SessionCore.lastCompletedWorkSetIndex(in: entry)
                                    let isPain = lastDone.map { store.currentStop(exId: exId, entryIdx: idx, setIdx: $0) == "pain" } ?? false
                                    actionRow(
                                        title: Text("Pain / Form"),
                                        systemImage: "exclamationmark.triangle",
                                        active: isPain,
                                        busy: false,
                                        disabled: lastDone == nil
                                    ) {
                                        if let lastDone {
                                            store.tagSet(entryIdx: idx, exId: exId, setIdx: lastDone, stop: isPain ? nil : "pain")
                                            dismiss()
                                        }
                                    }
                                }
                                if let si, entry.sets.indices.contains(si) {
                                    let row = entry.sets[si]
                                    if !store.usesStopTags && SessionCore.canSetFailure(entry: entry, row: row) {
                                        let isFail = row.failure == true
                                        actionRow(
                                            title: Text("Taken to failure"),
                                            systemImage: "gauge.with.dots.needle.100percent",
                                            active: isFail,
                                            busy: busy,
                                            disabled: !enabled
                                        ) {
                                            store.sendEdit(op: "setFailure", entryIdx: idx, exId: exId, setIdx: si, on: !isFail)
                                        }
                                    }
                                    if entry.mode == "reps" && !row.done {
                                        let canToggleWarmup = SessionCore.canSetWarmup(entry: entry, setIdx: si)
                                        actionRow(
                                            title: Text("Warm-up"),
                                            systemImage: "sunrise",
                                            active: row.warmup,
                                            busy: busy,
                                            disabled: !enabled || !canToggleWarmup
                                        ) {
                                            store.sendEdit(op: "setWarmup", entryIdx: idx, exId: exId, setIdx: si, on: !row.warmup)
                                        }
                                    }
                                }
                                if store.editTimedOut {
                                    Text("Didn't reach your iPhone")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Exercise options")
                                .font(.system(.caption2).weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)

                            actionRow(
                                title: Text("Exercise info"),
                                systemImage: "info.circle",
                                active: false,
                                busy: false,
                                disabled: false
                            ) {
                                route = .info
                            }

                            if store.supportsEdits {
                                actionRow(
                                    title: Text("Add exercise"),
                                    systemImage: "plus.circle.fill",
                                    active: false,
                                    busy: busy,
                                    disabled: !enabled || allPicks.isEmpty
                                ) {
                                    route = .add
                                }

                                let canReplace = SessionCore.canReplaceExercise(store.state, entry: entry, recording: recording)
                                actionRow(
                                    title: Text("Replace exercise"),
                                    systemImage: "arrow.triangle.2.circlepath",
                                    active: false,
                                    busy: busy,
                                    disabled: !enabled || !canReplace || replacePicks.isEmpty
                                ) {
                                    route = .replace
                                }
                                if hasLogged {
                                    Text("Replace it on your iPhone")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                let canDelete = SessionCore.canDeleteExercise(store.state, entry: entry, entryIdx: idx, recording: recording)
                                actionRow(
                                    title: Text("Delete exercise"),
                                    systemImage: "trash",
                                    active: false,
                                    busy: busy,
                                    disabled: !enabled || !canDelete,
                                    iconColor: .red
                                ) {
                                    confirmDelete = true
                                }
                                if hasLogged {
                                    Text("Delete it on your iPhone")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
                .sheet(item: $route) { target in
                    switch target {
                    case .info:
                        ExerciseInfoSheet(entry: entry)
                    case .add:
                        ExercisePickerSheet(title: Text("Add exercise"), picks: allPicks, confirmReplace: false) { pick in
                            route = nil
                            store.sendEdit(op: "addExercise", entryIdx: idx, exId: exId, newExId: pick.id)
                        }
                    case .replace:
                        ExercisePickerSheet(title: Text("Replace exercise"), picks: replacePicks, confirmReplace: true) { pick in
                            route = nil
                            store.sendEdit(op: "replaceExercise", entryIdx: idx, exId: exId, newExId: pick.id)
                        }
                    }
                }
                .confirmationDialog(Text("Delete exercise?"), isPresented: $confirmDelete) {
                    Button("Delete", role: .destructive) {
                        store.sendEdit(op: "deleteExercise", entryIdx: idx, exId: exId)
                    }
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
        .onAppear {
            store.clearEditError()
            switch SessionStore.demoScreen {
            case "exercise-info": route = .info
            case "picker-add": route = .add
            case "picker-replace": route = .replace
            default: break
            }
        }
        .onDisappear { store.clearEditError() }
        .onChange(of: entryIds) { _, _ in
            route = nil
            confirmDelete = false
            dismiss()
        }
    }

    private func actionRow(title: Text, systemImage: String, active: Bool, busy: Bool, disabled: Bool, iconColor: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(iconColor ?? (active ? Theme.accent : .white))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                title
                    .font(.system(.footnote).weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if busy {
                    ProgressView()
                        .frame(width: 16, height: 16)
                } else if active {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: Theme.tap)
            .modifier(Panel(active: active, bar: active))
            .contentShape(Rectangle())
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Read-only sheet showing exercise muscles, note, and optional already-cached animation clip.
struct ExerciseInfoSheet: View {
    @EnvironmentObject var store: SessionStore
    let entry: Entry

    var body: some View {
        let muscles = entry.muscles ?? []
        let note = (entry.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = store.clips[entry.id]
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: entry.name)
                    .font(.system(.headline).weight(.semibold))
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)

                if let clip {
                    ClipView(clip: clip, animating: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: 84)
                }

                if !muscles.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Muscles")
                            .font(.system(.caption2).weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Text(verbatim: muscles.joined(separator: ", "))
                            .font(.footnote)
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !note.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Notes")
                            .font(.system(.caption2).weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Text(verbatim: note)
                            .font(.footnote)
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if clip == nil && muscles.isEmpty && note.isEmpty {
                    Text("No extra details")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
        }
    }
}

/// Plain-button ScrollView picker over `active.picks` (avoids List tap-swallow bug on watchOS).
struct ExercisePickerSheet: View {
    let title: Text
    let picks: [PickExercise]
    let confirmReplace: Bool
    let onPick: (PickExercise) -> Void

    @State private var pending: PickExercise?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                title
                    .font(.system(.headline).weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.bottom, 2)

                ForEach(picks) { pick in
                    Button {
                        if confirmReplace {
                            pending = pick
                        } else {
                            onPick(pick)
                        }
                    } label: {
                        Text(verbatim: pick.name)
                            .font(.system(.footnote).weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: Theme.tap, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .modifier(Panel())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
        }
        .confirmationDialog(
            Text("Replace exercise?"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
        ) {
            if let pick = pending {
                Button("Replace") {
                    pending = nil
                    onPick(pick)
                }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        }
    }
}

/// The time so far and the calories, under the exercise's name, when the phone says to show them.
struct WorkoutExtras: View {
    @EnvironmentObject var store: SessionStore

    var body: some View {
        let show = store.show
        if show.showElapsed || show.showKcal {
            HStack(spacing: 6) {
                if show.showElapsed, let start = store.workoutStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .monospacedDigit()
                }
                if show.showKcal { CaloriesText(health: store.health) }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

/// The set's effort as a small disc beside Done: the scale's name over the number, in the phone's
/// colour for it, or a dash while it is not rated. A tap opens it on the crown.
struct EffortButton: View {
    let kind: String
    let value: Double?
    let tap: () -> Void

    var body: some View {
        let color = value.map { Effort.color(kind, $0) } ?? Color.white
        Button(action: tap) {
            VStack(spacing: -1) {
                Text(verbatim: Effort.name(kind)).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                Text(verbatim: value.map(formatNumber) ?? "–")
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: Theme.tap, height: Theme.tap)
            .modifier(GlassDisc(tint: value == nil ? nil : color.opacity(0.22),
                                fallback: value == nil ? Theme.dim : color.opacity(0.22)))
            .overlay(Circle().stroke(color.opacity(value == nil ? 0 : 0.9), lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityLabel(Text("Effort"))
        .accessibilityValue(value.map { Text(verbatim: "\(Effort.name(kind)) \(formatNumber($0))") } ?? Text("None"))
        .accessibilityHint(Text("Tap to change it."))
    }
}

extension Effort {
    /// The phone's effort band colours, hardest first.
    static func color(_ kind: String, _ value: Double) -> Color {
        [Color.purple, .red, .orange, .yellow, .green, .teal][band(kind, value)]
    }
}

/// The workout's active calories so far, redrawn only when they change (WorkoutManager throttles).
struct CaloriesText: View {
    @ObservedObject var health: WorkoutManager

    var body: some View {
        if let kcal = health.calories { Text(verbatim: "\(Int(kcal)) kcal") }
    }
}

/// A number you can tap to change: big, in a soft rounded tile so it reads as a control, its unit
/// small beside it and what it is in words under it.
struct ValueTile: View {
    let value: String
    let unit: String?
    let label: Text
    var tint: Color = .white
    var large = false
    let tap: () -> Void
    // The numbers are what a glance between sets is for: as big as the tile lets them be.
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var largeSize: CGFloat = 42
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        let borderColor: Color = dimmed ? Theme.dim : (contrast == .increased ? Theme.focusRim : Theme.hairline)

        Button(action: tap) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(verbatim: value)
                        .font(.system(size: large ? largeSize : size, weight: .semibold).monospacedDigit())
                    if let u = unit {
                        Text(verbatim: u).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                label.font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                    .dynamicTypeSize(...DynamicTypeSize.large)
            }
            .foregroundStyle(tint.opacity(dimmed ? 0.7 : 1))
            .frame(maxWidth: .infinity, minHeight: Theme.tap)
            .padding(.vertical, 3)
            // Always On: no lit tiles, only their outline (less light, the numbers still read).
            .background(tileShape.fill(dimmed ? Color.clear : Theme.surfaceActive))
            .overlay(tileShape.strokeBorder(borderColor, lineWidth: 1))
            .sideBar(!dimmed)
        }
        .buttonStyle(.plain)
        // VoiceOver: "Weight, 62.5 kg, button: tap to change it".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: unit.map { "\(value) \($0)" } ?? value))
        .accessibilityHint(Text("Tap to change it."))
        .accessibilityAddTraits(.isButton)
    }
}

/*
 * One value on a screen of its own, like setting a timer in Apple's apps: the value huge in the
 * middle in the accent colour (so it is clear what changes), − and + either side, the Digital
 * Crown turning it in the exercise's own steps (a tap of the crown at each), Done at the bottom.
 */
struct ValueEditor: View {
    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let field: EditField
    let entry: Entry
    let unit: String
    @State private var value: Double = 0
    /// Effort: where the crown was when the editor opened (left untouched, nothing is rated).
    @State private var opened: Double = 0
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 54

    /// The profile's effort scale; the effort editor turns a crown position (Effort.value).
    private var kind: String { store.effortKind ?? "rpe" }
    /// The step of the + and − buttons: for a weight the exercise's own (its plates or stack).
    private var step: Double {
        switch field {
        case .weight: return entry.step.flatMap { $0 > 0 ? $0 : nil } ?? (unit == "lb" ? 5 : 2.5)
        case .reps, .effort: return 1
        case .seconds: return 5
        }
    }
    /// The crown's and the buttons' step. a weight moves in 0.5 kg (weightStep).
    private var crownStep: Double { field == .weight ? weightStep(unit) : step }
    /// What shows and what is saved: the crown's value on its step (it glides between two).
    private var snapped: Double { (value / crownStep).rounded() * crownStep }
    private var range: ClosedRange<Double> {
        switch field {
        case .weight: return 0...(unit == "lb" ? 1500 : 700)
        case .reps: return 0...200
        case .seconds: return 5...3600
        case .effort: return 0...Double(Effort.notches(kind)?.count ?? 0)
        }
    }
    private var title: Text {
        switch field {
        case .weight: return entry.isBodyweight ? Text("Added weight") : Text("Weight")
        case .reps: return Text("Reps")
        case .seconds: return Text("Hold")
        case .effort: return Text(verbatim: Effort.name(kind))
        }
    }
    private var suffix: String? {
        switch field {
        case .weight: return unit
        case .reps, .effort: return nil
        case .seconds: return "s"
        }
    }
    /// What the big number says: the value, or for effort the rating at the crown (a dash: none).
    private var shown: String {
        guard field == .effort else { return formatNumber(snapped) }
        return Effort.value(kind, at: Int(value.rounded())).map(formatNumber) ?? "–"
    }
    private var shownColor: Color {
        guard field == .effort else { return Theme.accent }
        return Effort.value(kind, at: Int(value.rounded())).map { Effort.color(kind, $0) } ?? .secondary
    }

    var body: some View {
        VStack(spacing: 4) {
            title.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                StepButton(symbol: "minus", label: Text("Less")) { nudge(-crownStep) }
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(verbatim: shown)
                            .font(.system(size: size, weight: .semibold).monospacedDigit())
                            .foregroundStyle(shownColor)
                            .contentTransition(.numericText())
                        if let s = suffix { Text(verbatim: s).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    Image(systemName: "digitalcrown.arrow.clockwise.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                .focusable()
                .focused($focused)
                .digitalCrownRotation($value, from: range.lowerBound, through: range.upperBound, by: crownStep,
                                      sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(field == .effort && shown == "–" ? Text("None") : Text(verbatim: suffix.map { "\(shown) \($0)" } ?? shown))
                .accessibilityAdjustableAction { d in
                    switch d {
                    case .increment: nudge(crownStep)
                    case .decrement: nudge(-crownStep)
                    @unknown default: break
                    }
                }
                StepButton(symbol: "plus", label: Text("More")) { nudge(crownStep) }
            }
            if field == .weight {
                Text(verbatim: "± \(formatNumber(crownStep)) \(unit)").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            Button { save(); dismiss() } label: {
                Text("Done").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: Theme.tap)
            }
            .tint(Theme.accent)
        }
        .padding(.horizontal, 2)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onAppear {
            switch field {
            case .weight: value = store.weight
            case .reps: value = store.reps
            case .seconds: value = store.seconds
            // a set not rated yet opens on a hard working set; turned down to the dash it is none again
            case .effort: value = Double(Effort.position(kind, of: store.effort ?? Effort.start(kind)))
            }
            opened = value
            focused = true
        }
        // Effort: swiped away untouched, the set stays unrated (Done rates it as shown).
        .onDisappear { if field != .effort || value != opened || store.effort != nil { save() } }
    }

    private func nudge(_ d: Double) {
        // From where the crown left it (no snap to the step's grid, 8.5 + 2.5 is 11), kept
        // on the crown's grid.
        let next = ((value + d) / crownStep).rounded() * crownStep
        value = min(range.upperBound, max(range.lowerBound, next))
        WKInterfaceDevice.current().play(.click)
    }

    private func save() {
        switch field {
        case .weight: store.weight = max(0, snapped)
        case .reps: store.reps = max(0, value.rounded())
        case .seconds: store.seconds = max(5, snapped)
        case .effort: store.rate(Effort.value(kind, at: Int(value.rounded())))
        }
    }
}

/// The weigh-in before a workout started here, as the phone asks for it: the body weight on the
/// crown in two parts (whole units, then a tap on the tenth for the tenth), Save and start, or
/// start without. One crown in tenths ran a whole kilo away in a flick.
struct WeighInView: View {
    @EnvironmentObject var store: SessionStore
    enum Part: Hashable { case whole, tenth }
    @FocusState private var part: Part?
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 40

    private var whole: Binding<Double> {
        Binding(get: { WeighIn.parts(store.bodyWeight).whole },
                set: { store.bodyWeight = WeighIn.join(whole: $0, tenth: WeighIn.parts(store.bodyWeight).tenth) })
    }
    private var tenth: Binding<Double> {
        Binding(get: { WeighIn.parts(store.bodyWeight).tenth },
                set: { store.bodyWeight = WeighIn.join(whole: WeighIn.parts(store.bodyWeight).whole, tenth: $0) })
    }

    var body: some View {
        let p = WeighIn.parts(store.bodyWeight)
        ScrollView {
            VStack(spacing: 6) {
                Text("Quick check-in").font(.system(.headline))
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    digits(String(Int(p.whole)), .whole, whole, 20...(store.unit == "lb" ? 700 : 320))
                    Text(verbatim: ".").font(.system(size: size, weight: .semibold)).foregroundStyle(.secondary)
                    digits(String(Int(p.tenth)), .tenth, tenth, 0...9)
                    Text(verbatim: " " + store.unit).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: Theme.tap)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Body weight"))
                .accessibilityValue(Text(verbatim: String(format: "%.1f %@", store.bodyWeight, store.unit)))
                .accessibilityHint(Text("Turn the Digital Crown to change it."))
                .accessibilityAdjustableAction { d in
                    let v = store.bodyWeight + (d == .increment ? 0.1 : -0.1)
                    let q = WeighIn.parts(v)
                    store.bodyWeight = WeighIn.join(whole: q.whole, tenth: q.tenth)
                }
                Button { store.finishWeighIn(save: true) } label: {
                    Text("Save & start workout").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: Theme.tap)
                }
                .tint(Theme.accent)
                Button { store.finishWeighIn(save: false) } label: {
                    Text("Start without weighing in").font(.footnote).frame(maxWidth: .infinity, minHeight: Theme.tap)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Button(role: .cancel) { store.cancelWeighIn() } label: {
                    Text("Cancel").font(.footnote).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .onAppear { part = .whole }
    }

    /// One part of the number: the one the crown turns is in the accent colour on a soft tile,
    /// a tap on the other one hands the crown to it.
    private func digits(_ text: String, _ which: Part, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        let on = part == which
        return Text(verbatim: text)
            .font(.system(size: which == .whole ? size : size * 0.8, weight: .semibold).monospacedDigit())
            .foregroundStyle(on ? Theme.accent : Color.white)
            .contentTransition(.numericText())
            .padding(.horizontal, 4)
            .frame(minWidth: Theme.tap * 0.7, minHeight: Theme.tap)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .fill(on ? Theme.surfaceActive : Color.clear))
            .contentShape(Rectangle())
            .focusable()
            .focused($part, equals: which)
            .digitalCrownRotation(value, from: range.lowerBound, through: range.upperBound, by: 1,
                                  sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
            .onTapGesture { part = which }
    }
}

/// One segment per set in a strip: filled when done, framed when it is the one up, yellow and short
/// for a warm-up, half-filled for a per-side set with one side done, dashed when skipped. A tap picks a set.
struct SetDots: View {
    let entry: Entry
    let current: Int?
    let skipped: (Int) -> Bool
    let pick: (Int) -> Void
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(entry.sets.enumerated()), id: \.offset) { pair in
                let s = pair.element
                let color = s.warmup ? Theme.warmup : Color.white
                let half = !s.done && (s.sides.map { $0.L.done || $0.R.done } ?? false)
                let segment = RoundedRectangle(cornerRadius: 2)
                segment
                    .fill(s.done ? color : (half ? color.opacity(0.5) : Theme.dim))
                    .overlay(segment.stroke(color, lineWidth: pair.offset == current ? 1.5 : 0))
                    .overlay(segment.stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [1.5, 1.5]))
                        .opacity(skipped(pair.offset) && !s.done ? 1 : 0))
                    .frame(width: s.warmup ? 8 : 13, height: s.warmup ? 5 : 7)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
                    .onTapGesture { if !s.done { pick(pair.offset) } }
            }
        }
        .opacity(dimmed ? 0.6 : 1)
        // VoiceOver: "Set 2 of 4, 1 done", swipe up or down to pick another set.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Set \((current ?? 0) + 1) of \(entry.sets.count)"))
        .accessibilityValue(Text("\(entry.sets.filter { $0.done }.count) done"))
        .accessibilityAdjustableAction { direction in
            let open = entry.sets.indices.filter { !entry.sets[$0].done }
            guard let cur = current, let at = open.firstIndex(of: cur) else { return }
            switch direction {
            case .increment: if at + 1 < open.count { pick(open[at + 1]) }
            case .decrement: if at > 0 { pick(open[at - 1]) }
            @unknown default: break
            }
        }
    }
}

/// After the last exercise: one round button, finish and save (on the phone, as its Finish and save).
struct FinishPage: View {
    @EnvironmentObject var store: SessionStore
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 8) {
            Text(verbatim: store.workout?.name ?? "")
                .font(.system(.footnote).weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            RoundButton(systemImage: "flag.checkered", label: Text("Finish workout")) { confirming = true }
            // Back to the list of exercises.
            EdgeButton(systemImage: "list.bullet", label: Text("Exercises")) { store.browsing = true }
            let p = store.progress
            if p.total > 0 {
                Text("\(p.done) of \(p.total) sets").font(.caption2).foregroundStyle(.secondary)
            }
            if store.offline {
                Text("Saved on the watch, syncs later").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .confirmationDialog("Finish workout?", isPresented: $confirming) {
            Button("Finish and save") { store.finish() }
            Button("Discard workout", role: .destructive) { store.discard() }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/* ---------- the rest, and a hold: a ring counting down ---------- */

/// A ring that empties from `start` to `end`. With the wrist down (Always On) it moves once a
/// second, not four times: the screen is updated rarely then anyway, and each update costs.
struct CountdownRing: View {
    let start: Date
    let end: Date
    var color: Color = Theme.accent
    var lineWidth: CGFloat = 5
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        TimelineView(.periodic(from: .now, by: dimmed ? 1 : 0.25)) { ctx in
            let total = max(1, end.timeIntervalSince(start))
            let left = max(0, end.timeIntervalSince(ctx.date))
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: CGFloat(left / total))
                    .stroke(color.opacity(dimmed ? 0.6 : 1), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Compact inline rest bar shown on ExercisePage and ExerciseList while a rest runs so the lifter
/// can keep adjusting the next set's weight, reps, and set dots during rest.
struct RestStrip: View {
    @EnvironmentObject var store: SessionStore
    let end: Date
    /// `true` on ExerciseList (framed like a row panel); `false` on ExercisePage (compact inline row).
    var inList = false
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.dynamicTypeSize) private var typeSize

    private var ready: Bool { store.hrReadyAt != nil }
    private var ringColor: Color { ready ? .green : Theme.accent }
    private var countdownColor: Color { ready ? .green : (inList ? .white : Theme.accent) }
    private var showRing: Bool { store.show.restRing && (inList || !typeSize.isAccessibilitySize) }

    var body: some View {
        if inList {
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 34)
                .modifier(Panel(active: !dimmed, bar: !dimmed))
        } else {
            content
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)
                .frame(height: 19)
        }
    }

    private var content: some View {
        HStack(spacing: 5) {
            if showRing {
                CountdownRing(start: store.restStartedAt ?? end.addingTimeInterval(-90), end: end,
                              color: ringColor, lineWidth: inList ? 2.5 : 2)
                    .frame(width: inList ? 16 : 12, height: inList ? 16 : 12)
            }
            HStack(spacing: 3) {
                if ready {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                }
                Text(timerInterval: min(Date(), end)...end, countsDown: true)
                    .font(.system(size: inList ? 14 : 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(countdownColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(ready ? Text("Ready") : Text("Rest"))

            Spacer(minLength: 4)

            // Keep buttons in hierarchy during Always On so wrist raise causes zero layout reflow.
            HStack(spacing: 8) {
                Button { store.addRest(15) } label: {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: inList ? 30 : 26, height: inList ? 24 : 18)
                        .background(Capsule().fill(Theme.dim))
                        .padding(.vertical, inList ? 4 : 7)
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                        .padding(.vertical, inList ? -4 : -7)
                        .padding(.horizontal, -3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("+15s"))

                Button { store.skipRestAndGo() } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: inList ? 30 : 26, height: inList ? 24 : 18)
                        .background(Capsule().fill(Theme.dim))
                        .padding(.vertical, inList ? 4 : 7)
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                        .padding(.vertical, inList ? -4 : -7)
                        .padding(.horizontal, -3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Skip"))
            }
            .opacity(dimmed ? 0 : 1)
            .allowsHitTesting(!dimmed)
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

/// Compact 3-chip observable effort strip (`Easy · Slowed · Limit`) shown on ExercisePage after a
/// completed working set in `"stop"` mode. Uses `ViewThatFits` so 40 mm Watch SE never truncates or
/// pushes Done / stepper off the first screen across EN / ZH / JA and `demoAX`.
private struct EffortTagStrip: View {
    @EnvironmentObject var store: SessionStore
    let target: SessionStore.StopTagTarget
    @Environment(\.isLuminanceReduced) private var dimmed

    private var selected: String? {
        store.currentStop(exId: target.exId, entryIdx: target.entryIdx, setIdx: target.setIdx)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chipRow(compact: false)
            chipRow(compact: true)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 22)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .opacity(dimmed ? 0 : 1)
        .allowsHitTesting(!dimmed)
    }

    private func chipRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 3 : 4) {
            chip(id: "easy", title: Text("Easy"), icon: "bolt.fill", compact: compact)
            chip(id: "slowed", title: Text("Slowed"), icon: "gauge.with.dots.needle.67percent", compact: compact)
            chip(id: "limit", title: Text("Limit"), icon: "flame.fill", compact: compact)
        }
    }

    private func chip(id: String, title: Text, icon: String, compact: Bool) -> some View {
        let on = selected == id
        return Button {
            store.tagSet(entryIdx: target.entryIdx, exId: target.exId, setIdx: target.setIdx, stop: on ? nil : id)
        } label: {
            Group {
                if compact {
                    HStack(spacing: 2) {
                        Image(systemName: icon)
                            .font(.system(size: 9, weight: .semibold))
                        title
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                } else {
                    title
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(on ? Theme.ink : .white)
            .padding(.horizontal, compact ? 5 : 7)
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .background(Capsule().fill(on ? Theme.accent : Theme.dim))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A timed set running: the ring counts the hold down; Stop ends it early with what it lasted.
struct HoldView: View {
    @EnvironmentObject var store: SessionStore
    let end: Date
    @Environment(\.isLuminanceReduced) private var dimmed
    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 48

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                CountdownRing(start: store.holdStartedAt ?? end, end: end)
                VStack(spacing: 1) {
                    Text(store.entry?.name ?? "").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    Text(timerInterval: min(Date(), end)...end, countsDown: true)
                        .font(.system(size: countdownSize, weight: .semibold).monospacedDigit())
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .multilineTextAlignment(.center)
                    Text("Hold").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
            }
            .aspectRatio(1, contentMode: .fit)
            .padding(.horizontal, 6)
            HStack {
                Spacer()
                EdgeButton(systemImage: "stop.fill", label: Text("Stop")) { store.endHold(early: true) }
            }
            .clearOfCorners()
            .opacity(dimmed ? 0 : 1)
        }
        .ignoresSafeArea(edges: .bottom)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/* ---------- the end of a workout ---------- */

struct SummaryView: View {
    private struct MetricItem: Identifiable {
        let id: String
        let label: Text
        let value: Text
    }

    @EnvironmentObject var store: SessionStore
    @Environment(\.locale) private var locale
    let summary: WorkoutSummary

    private var numericMetrics: [MetricItem] {
        var items: [MetricItem] = []
        if let d = summary.duration {
            items.append(MetricItem(id: "time", label: Text("Time"), value: Text(verbatim: SummaryView.duration(d, locale: locale))))
        }
        items.append(MetricItem(id: "sets", label: Text("Sets"), value: Text(verbatim: "\(summary.sets)")))
        if summary.volume > 0 {
            items.append(MetricItem(
                id: "volume",
                label: Text("Volume"),
                value: Text(verbatim: "\(summary.volume.formatted(.number.precision(.fractionLength(0)))) \(summary.unit)")
            ))
        }
        if let kcal = summary.calories {
            items.append(MetricItem(
                id: "calories",
                label: Text("Calories"),
                value: Text(
                    Measurement(value: kcal, unit: UnitEnergy.kilocalories),
                    format: .measurement(
                        width: .abbreviated,
                        usage: .asProvided,
                        numberFormatStyle: .number.precision(.fractionLength(0))
                    ).locale(locale)
                )
            ))
        }
        return items
    }

    var body: some View {
        let metrics = numericMetrics
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: summary.endedOnPhone ? "iphone" : "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                            Text(summary.endedOnPhone ? LocalizedStringKey("Ended on your iPhone") : LocalizedStringKey("Workout saved"))
                                .font(.system(.headline).weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(verbatim: summary.name)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(metrics.enumerated()), id: \.element.id) { i, item in
                            if i > 0 { Theme.hairline.frame(height: 1) }
                            ledgerRow(item.label, item.value)
                        }
                        if let avg = summary.hrAvg, let top = summary.hrMax {
                            Theme.hairline.frame(height: 1)
                            ledgerRow(Text("Heart rate"), Text("\(Int(avg)) avg · \(Int(top)) max"), color: .red)
                        }
                    }
                    .modifier(Panel())

                    if !summary.prs.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label { Text("Personal records") } icon: { Image(systemName: "trophy.fill").foregroundStyle(Theme.record) }
                                .font(.caption.weight(.semibold))
                            ForEach(summary.prs, id: \.self) { name in
                                Text(verbatim: name).font(.footnote)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(Panel(border: Theme.record.opacity(0.45)))
                        .accessibilityElement(children: .combine)
                    }
                    if store.offline {
                        Label { Text("Saved on the watch, syncs later") } icon: { Image(systemName: "iphone.slash") }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button { store.closeSummary() } label: {
                        Text("Done")
                            .font(.system(.body).weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: Theme.tap)
                    }
                    .modifier(GlassProminentButton())
                    .tint(Theme.accent)
                    .padding(.top, 4)
                    .id("done")
                }
                .padding(.horizontal, 4)
                // The title starts under the clock, not beside it (it ran into the time on 41 mm).
                .padding(.top, 14)
            }
            // CI: the end of the summary too (heart rate, calories, records).
            .onAppear { if SessionStore.demoScreen == "summary-end" { reader.scrollTo("done", anchor: .bottom) } }
        }
    }

    /// Label and value on one line; a long value or large text puts the value under its label.
    private func ledgerRow(_ label: Text, _ value: Text, color: Color = .white) -> some View {
        let name = label.font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
        let number = value.font(.system(.headline).weight(.semibold).monospacedDigit()).foregroundStyle(color)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                name
                Spacer(minLength: 4)
                number.lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                name.minimumScaleFactor(0.75)
                number.lineLimit(2).minimumScaleFactor(0.65).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    /// "52 min", "1 h 5 min", in the watch's language.
    static func duration(_ seconds: Double, locale: Locale = .current) -> String {
        let f = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = locale
        f.calendar = calendar
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .short
        return f.string(from: max(60, seconds)) ?? ""
    }
}

/* ---------- an exercise's animation, sent by the phone for this workout ---------- */

/// Decoded once, when it arrived (SessionStore.frames); here only cycled through, and not at all
/// with the wrist down.
struct ClipView: View {
    let clip: ClipFrames
    /// Only the exercise on screen moves; the pages next to it (kept alive by the pager) stand still.
    var animating = true
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        Group {
            // (SessionStore.demoAOD: CI's Always On, which the pager's pages don't get as an environment value)
            if dimmed || SessionStore.demoAOD || !animating || clip.images.count < 2 {
                // Wrist down or off screen: one still frame, no timeline at all.
                frame(clip.images[0])
            } else {
                TimelineView(.animation(minimumInterval: max(1.0 / 12, clip.duration / Double(clip.images.count)))) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: max(0.1, clip.duration))
                    let i = min(clip.images.count - 1, Int(t / max(0.1, clip.duration) * Double(clip.images.count)))
                    frame(clip.images[i])
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func frame(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/* ---------- Apple Health ---------- */

/// "♥ 128" while the workout session measures it; nothing otherwise.
struct HeartRateBadge: View {
    @ObservedObject var health: WorkoutManager

    var body: some View {
        if let hr = health.heartRate {
            HStack(spacing: 2) {
                Image(systemName: "heart.fill").font(.system(size: 9))
                Text(verbatim: "\(Int(hr.rounded()))").font(.caption2.monospacedDigit())
            }
            .foregroundStyle(.red)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Heart rate"))
            .accessibilityValue(Text(verbatim: "\(Int(hr.rounded()))"))
        } else if health.measuring {
            HStack(spacing: 2) {
                Image(systemName: "heart").font(.system(size: 9))
                Text("measuring").font(.caption2)
            }
            .foregroundStyle(.secondary)
        }
    }
}

/* ---------- hidden: what arrived from the phone ---------- */

struct DebugView: View {
    @EnvironmentObject var store: SessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "workout: \(store.workout?.id ?? "none")").font(.caption2)
                Text(verbatim: "pending ticks: \(store.state.pending.count)").font(.caption2)
                Text(verbatim: "started here: \(store.state.startedHere ?? "-")").font(.caption2)
                Text(verbatim: "clips: \(store.clips.count)").font(.caption2)
                Text(verbatim: "health: \(store.health.enabled ? "on" : "off"), \(store.health.running ? "running" : "idle")").font(.caption2)
                Divider()
                ForEach(Array(store.clipLog.reversed().enumerated()), id: \.offset) { pair in
                    Text(verbatim: pair.element).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// How hard the workout was, asked once at its end and not skippable. Five levels on
/// the crown (low sensitivity, one detent each) or a tap on a bar, then the check.
struct EffortRatingView: View {
    @EnvironmentObject var store: SessionStore
    @State private var level = 3.0
    static let words: [LocalizedStringKey] = ["Very easy", "Easy", "Moderate", "Hard", "All out"]

    var body: some View {
        let n = min(5, max(1, Int(level.rounded())))
        VStack(spacing: 5) {
            HStack {
                Text("How hard was it?").font(.headline).lineLimit(2).minimumScaleFactor(0.6)
                Spacer()
                Button { store.rateSession(n) } label: {
                    Image(systemName: "checkmark").font(.headline).foregroundStyle(Theme.ink)
                        .frame(width: 36, height: 36).modifier(GlassDisc(tint: Theme.accent, fallback: Theme.accent))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Save"))
            }
            NotchBars(count: 5, selected: n - 1) { level = Double($0 + 1) }
            HStack(spacing: 10) {
                Text(verbatim: "\(n)").font(.headline.monospacedDigit()).foregroundStyle(Theme.ink)
                    .frame(width: 30, height: 30).background(Circle().fill(Theme.accent))
                Text(Self.words[n - 1]).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .modifier(Panel())
            .padding(.horizontal, 12)  // clear of the display's round corners
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
        .ignoresSafeArea(edges: .bottom)  // 42 mm has no room for the bars otherwise
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .focusable()
        .digitalCrownRotation($level, from: 1, through: 5, by: 1, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(Self.words[n - 1]))
        .accessibilityAdjustableAction { d in level = min(5, max(1, level + (d == .increment ? 1 : -1))) }
    }
}

/// One bar per answer, taller to the right. The bars take whatever height the page has left, so
/// the header stays below the clock and the answer stays on screen (42 mm).
struct NotchBars: View {
    let count: Int
    let selected: Int
    let pick: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<count, id: \.self) { k in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(k == selected ? Theme.accent : Color.white.opacity(k < selected ? 0.35 : 0.15))
                        .frame(height: geo.size.height * (0.3 + 0.7 * CGFloat(k) / CGFloat(max(1, count - 1))))
                        .contentShape(Rectangle())
                        .onTapGesture { pick(k) }
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(minHeight: 28)  // never squeezed away
        .accessibilityHidden(true)
    }
}

/// After Done on a work set, how many more reps were left in it (RIR, or RPE when the
/// profile logs that), laid out like the workout's how-hard page: a bar per answer (taller is
/// the larger number), the crown at low sensitivity or a tap. Not skippable: the rest starts at the check.
struct RirView: View {
    @EnvironmentObject var store: SessionStore
    @State private var position = 0.0

    var body: some View {
        let kind = store.effortKind ?? "rir"
        // Smallest to largest, left to right: 5+ RIR is the tallest bar (as the user reads it).
        let notches = (Effort.notches(kind) ?? [5, 4, 3, 2, 1, 0]).sorted()
        let i = min(notches.count - 1, max(0, Int(position.rounded())))
        let label = { (v: Double) in kind == "rir" && v >= 5 ? "5+" : formatNumber(v) }
        VStack(spacing: 5) {
            HStack {
                Text(kind == "rpe" ? "How hard was the set?" : "Reps left in the tank?").font(.headline).lineLimit(2).minimumScaleFactor(0.6)
                Spacer()
                Button { store.answerRir(notches[i]) } label: {
                    Image(systemName: "checkmark").font(.headline).foregroundStyle(Theme.ink)
                        .frame(width: 36, height: 36).modifier(GlassDisc(tint: Theme.accent, fallback: Theme.accent))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Save"))
            }
            // Stage E: the reps the set is logged with (the counter filled them in at Done), to correct here.
            if let r = store.heldNumbers?.r {
                HStack(spacing: 8) {
                    StepButton(symbol: "minus", label: Text("Fewer reps")) { store.adjustHeldReps(by: -1) }
                    (Text(verbatim: formatNumber(r)).font(.title3.monospacedDigit().bold()) + Text(verbatim: " ") + Text("Reps").font(.footnote))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                    StepButton(symbol: "plus", label: Text("More reps")) { store.adjustHeldReps(by: 1) }
                }
            }
            NotchBars(count: notches.count, selected: i) { position = Double($0) }
            HStack(spacing: 10) {
                Text(verbatim: label(notches[i])).font(.headline.monospacedDigit()).foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 30).background(Capsule().fill(Theme.accent))
                Text(verbatim: Effort.name(kind)).font(.headline)
                Spacer()
                if let hint = store.velocityRirHint {
                    Text(verbatim: "~\(hint) RIR (exp.)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .modifier(Panel())
            .padding(.horizontal, 12)  // clear of the display's round corners
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
        .ignoresSafeArea(edges: .bottom)  // 42 mm has no room for the bars otherwise
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .focusable()
        .digitalCrownRotation($position, from: 0, through: Double(notches.count - 1), by: 1, sensitivity: .low,
                              isContinuous: false, isHapticFeedbackEnabled: true)
        .onAppear { position = Double(notches.firstIndex(of: Effort.start(kind)) ?? 0) }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: "\(Effort.name(kind)) \(label(notches[i]))"))
        .accessibilityAdjustableAction { d in position = min(Double(notches.count - 1), max(0, position + (d == .increment ? 1 : -1))) }
        .accessibilityAction(named: Text("Fewer reps")) { store.adjustHeldReps(by: -1) }
        .accessibilityAction(named: Text("More reps")) { store.adjustHeldReps(by: 1) }
    }
}
