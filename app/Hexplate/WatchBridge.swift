import HexplateCore
import Observation
import SwiftUI
import HealthKit
import OSLog
import WatchConnectivity

/// Observable `@MainActor` snapshot of the Apple Watch connection and last reported Watch status,
/// displayed in Settings → Apple Watch and used by `WatchBridge.openOnWatch`.
@MainActor
@Observable
final class WatchLinkStatus {
    static let shared = WatchLinkStatus()

    var isSupported = WCSession.isSupported()
    var isActivated = false
    var isPaired = false
    var isWatchAppInstalled = false
    var isReachable = false
    var watchHealth: String?
    var watchVersion: String?
    var watchStatusAt: Date?
    var lastLaunchIssue: String?
    var logLineCount = 0
}

/// The phone's end of the Apple Watch link.
///
/// Phone → watch: the snapshot (HexplateCore WatchLink.snapshot) as the application context, and as
/// a message too when the watch is reachable. Watch → phone: events sent with transferUserInfo.
/// Each is written to a file before the delegate returns (iOS may suspend the app right after),
/// then applied once by its id.
///
/// ponytail: exercise animations are not sent yet.
final class WatchBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchBridge()
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.hexplate.app", category: "watch")

    private struct WatchStatusRecord: Codable {
        let health: String
        let version: String
        let at: Double
    }

    private let queue = DispatchQueue(label: "hexplate.watch-events")
    private var lastSent: String?
    @MainActor private weak var model: AppModel?
    @MainActor private weak var timer: RestTimer?
    @MainActor private var pendingWatchOpen: WatchLink.PendingOpen?
    @MainActor private var lastWatchStatusMs: Double = 0
    /// In-memory echo of the last applied Watch `edit` event id for the active workout (never persisted).
    @MainActor private var lastEdit: (wid: String, id: String)?

    private static var eventsFile: URL { URL.applicationSupportDirectory.appending(path: "Hexplate/watch-events.json") }
    private static let appliedKey = "watchApplied"
    private static let activeKey = "watchActiveId", activeAtKey = "watchActiveAt"
    private static let statusKey = "watchLastStatus"

    @MainActor
    func start(model: AppModel, timer: RestTimer) {
        self.model = model
        self.timer = timer
        loadPersistedWatchStatus()
        refreshLinkState()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    @MainActor
    func refreshLinkState() {
        let ui = WatchLinkStatus.shared
        let supported = WCSession.isSupported()
        ui.isSupported = supported
        guard supported else {
            ui.isActivated = false
            ui.isPaired = false
            ui.isWatchAppInstalled = false
            ui.isReachable = false
            return
        }
        let wc = WCSession.default
        let activated = wc.activationState == .activated
        ui.isActivated = activated
        if activated {
            ui.isPaired = wc.isPaired
            ui.isWatchAppInstalled = wc.isWatchAppInstalled
            ui.isReachable = wc.isReachable
        } else {
            ui.isPaired = false
            ui.isWatchAppInstalled = false
            ui.isReachable = false
        }
    }

    @MainActor
    private func loadPersistedWatchStatus() {
        guard let data = UserDefaults.standard.data(forKey: Self.statusKey),
              let saved = try? JSONDecoder().decode(WatchStatusRecord.self, from: data) else { return }
        lastWatchStatusMs = saved.at
        let ui = WatchLinkStatus.shared
        ui.watchHealth = saved.health
        ui.watchVersion = saved.version.isEmpty ? nil : saved.version
        ui.watchStatusAt = saved.at > 0 ? Date(timeIntervalSince1970: saved.at / 1000) : nil
    }

    @MainActor
    private func recordWatchStatus(health: String, version: String, at: Double) {
        guard at >= lastWatchStatusMs else { return }
        lastWatchStatusMs = at
        let record = WatchStatusRecord(health: health, version: version, at: at)
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: Self.statusKey)
        }
        let ui = WatchLinkStatus.shared
        ui.watchHealth = health
        ui.watchVersion = version.isEmpty ? nil : version
        ui.watchStatusAt = at > 0 ? Date(timeIntervalSince1970: at / 1000) : nil
        if health == "on" {
            ui.lastLaunchIssue = nil
        }
    }

    // MARK: Phone → watch

    @MainActor
    func send() {
        let wc = WCSession.default
        guard WCSession.isSupported(), let model else { return }
        guard wc.activationState == .activated, wc.isPaired, wc.isWatchAppInstalled else {
            note("send skipped: activated \(wc.activationState == .activated) paired \(wc.isPaired) installed \(wc.isWatchAppInstalled)")
            return
        }
        let ends = timer?.end.flatMap { timer?.kind == .rest ? $0.timeIntervalSince1970 * 1000 : nil }
        // The phone's Start set, for a minute (the watch acts on it once).
        let fresh = { (x: AppModel.WatchSet?) -> [String: JSONValue]? in
            x.flatMap { model.now - $0.at < 60_000 ? $0 : nil }
                .map { ["entryIdx": .number(Double($0.entryIdx)), "setIdx": .number(Double($0.setIdx)), "at": .number($0.at)] }
        }
        let activeWid = model.active?["id"]?.stringValue
        if lastEdit?.wid != activeWid { lastEdit = nil }
        // The watch takes the name packs' codes ("zh-TW", "ja"); English stays "en".
        var snap = WatchLink.snapshot(model.root, today: model.today, restEndsAt: ends, health: UserDefaults.standard.bool(forKey: "health"),
                                      lang: ExerciseNames.packKey[Theme.language] ?? Theme.language, startSet: fresh(model.watchStart), doneSet: fresh(model.watchDone),
                                      lastEditId: lastEdit?.id, localize: { String(localized: String.LocalizationValue($0)) }, catalog: model.catalog)
        if let gone = UserDefaults.standard.stringArray(forKey: "watchDiscarded") { snap["discarded"] = .array(gone.map { .string($0) }) }
        guard let data = try? JSONEncoder().encode(JSONValue.object(snap)), let json = String(data: data, encoding: .utf8), json != lastSent else { return }
        let a = snap["active"]?.object
        let done = (a?["entries"]?.arrayValue ?? []).reduce(0) { $0 + ($1.object?["sets"]?.arrayValue ?? []).filter { $0.object?["done"] == .bool(true) }.count }
        let what = a.map { "w=\($0["id"]?.stringValue ?? "-") done=\(done)" } ?? "no workout"
        let d = UserDefaults.standard
        d.set(model.active?["id"]?.stringValue, forKey: Self.activeKey)
        d.set(model.now, forKey: Self.activeAtKey)
        let payload: [String: Any] = ["snapshot": json, "at": Date().timeIntervalSince1970]
        do {
            try wc.updateApplicationContext(payload)
            lastSent = json
        } catch {
            note("snap -> \(what) failed: \(error.localizedDescription) (\(json.utf8.count) bytes)")
            return
        }
        note("snap -> \(what) reachable=\(wc.isReachable) app=\(UIApplication.shared.applicationState == .active ? "open" : "background") (\(json.utf8.count) bytes)")
        if wc.isReachable {
            // @Sendable: WatchConnectivity calls this on its own queue; a main-actor closure traps there.
            wc.sendMessage(payload, replyHandler: nil) { @Sendable [weak self] error in self?.note("snap message failed: \(error.localizedDescription)") }
        }
    }

    // MARK: The link's own log

    /// Last 500 lines of what went between phone and watch (Application Support/Hexplate/watch-link.log),
    /// the phone's half of the watch's watchlog: when a snapshot went out or why not, each event that came in.
    private static var linkLog: URL { URL.applicationSupportDirectory.appending(path: "Hexplate/watch-link.log") }
    private nonisolated func note(_ line: String) {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss.SSS"
        let stamped = "\(f.string(from: Date())) \(line)"
        log.info("\(stamped, privacy: .public)")
        queue.async {
            try? FileManager.default.createDirectory(at: Self.linkLog.deletingLastPathComponent(), withIntermediateDirectories: true)
            let old = (try? String(contentsOf: Self.linkLog, encoding: .utf8))?.split(separator: "\n").suffix(499).map(String.init) ?? []
            try? (old + [stamped]).joined(separator: "\n").appending("\n").write(to: Self.linkLog, atomically: true, encoding: .utf8)
        }
    }

    /// Creates a consistent snapshot of `watch-link.log` in the temporary folder for `ShareLink`.
    @MainActor
    func prepareLogShareURL() -> URL {
        refreshLinkState()
        let outURL = URL.temporaryDirectory.appending(path: "watch-link.log")
        let snapshot: String = queue.sync {
            let existing = (try? String(contentsOf: Self.linkLog, encoding: .utf8)) ?? ""
            if !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }
            return "# Hexplate Watch Link Log (no events recorded yet)\n"
        }
        try? snapshot.write(to: outURL, atomically: true, encoding: .utf8)
        WatchLinkStatus.shared.logLineCount = snapshot.split(separator: "\n").filter { !$0.hasPrefix("#") }.count
        return outURL
    }

    /// Cancels any deferred Watch launch retry when a workout ends, is discarded, or the Watch responds.
    @MainActor
    func cancelPendingWatchOpen(workoutId: String? = nil) {
        guard let pending = pendingWatchOpen else { return }
        guard workoutId == nil || pending.workoutId == workoutId else { return }
        pendingWatchOpen = nil
        note("watch app open retry cancelled (wid=\(pending.workoutId))")
    }

    /// A workout started on the phone opens the watch app (HealthKit launches it with a workout
    /// configuration; Watch/HexplateWatchApp.swift handle(_:)). Pre-checks the Watch's last reported
    /// Apple Health status and logs full diagnostics to `watch-link.log`.
    @MainActor
    func openOnWatch(workoutId: String? = nil) {
        refreshLinkState()
        let wid = workoutId ?? model?.active?["id"]?.stringValue
        let ui = WatchLinkStatus.shared
        let decision = WatchLink.launchDecision(
            supported: ui.isSupported,
            activated: ui.isActivated,
            paired: ui.isPaired,
            installed: ui.isWatchAppInstalled,
            healthAvailable: HealthService.shared.isAvailable,
            watchHealth: ui.watchHealth
        )
        switch decision {
        case .deferUntilActivated:
            if let wid {
                pendingWatchOpen = WatchLink.PendingOpen(workoutId: wid, now: Date().timeIntervalSince1970)
                note("watch app open deferred: session not activated yet (wid=\(wid))")
            } else {
                note("watch app not opened: session not activated and no active workout")
            }
            return
        case .skipNotReady(let reason):
            note("watch app not opened: \(reason) (wid=\(wid ?? "-"))")
            return
        case .skipWatchHealthDisabled(let status):
            ui.lastLaunchIssue = status
            note("watch app not opened: watch health=\(status) (wid=\(wid ?? "-"))")
            return
        case .attempt(let healthLabel):
            ui.lastLaunchIssue = nil
            note("open on watch: requesting startWatchApp (watchHealth=\(healthLabel) wid=\(wid ?? "-"))")
        }
        Task {
            do {
                let result = try await HealthService.shared.startWatchStrengthWorkout()
                let errPart = result.requestAuthError.map { " reqErr=\($0)" } ?? ""
                note("open on watch: startWatchApp ok workoutAuth=\(result.workoutAuthStatus)\(errPart) (wid=\(wid ?? "-"))")
            } catch {
                let ns = error as NSError
                note("watch app not opened: domain=\(ns.domain) code=\(ns.code) \(ns.localizedDescription) (wid=\(wid ?? "-"))")
            }
        }
    }

    // MARK: Watch → phone

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let json = userInfo["event"] as? String, let data = json.data(using: .utf8),
              let ev = try? JSONDecoder().decode(JSONValue.self, from: data), ev.object?["id"]?.stringValue != nil else { return }
        queue.sync {
            var events = Self.readEvents()
            if !events.contains(where: { $0.object?["id"] == ev.object?["id"] }) {
                events.append(ev)
                Self.writeEvents(events)
            }
        }
        let o = ev.object ?? [:]
        note("ev <- \(o["type"]?.stringValue ?? "?") w=\(o["wid"]?.stringValue ?? "-") e\(o["entryIdx"]?.numberValue.map { String(Int($0)) } ?? "-")s\(o["setIdx"]?.numberValue.map { String(Int($0)) } ?? "-")")
        Task { @MainActor in self.drain() }
    }

    /// The same event sent as a message when the phone was in reach (the user info copy follows).
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        // Live calories: a passing reading for the workout screen, not an event to keep.
        if let kcal = message["kcal"] as? Double, let wid = message["wid"] as? String {
            Task { @MainActor in
                self.model?.watchKcal = (wid, kcal)
                self.cancelPendingWatchOpen(workoutId: wid)
            }
            return
        }
        self.session(session, didReceiveUserInfo: message)
    }

    /// Applies the queued events (each once) and empties the queue.
    @MainActor
    func drain() {
        guard let model else { return }
        let events = queue.sync { Self.readEvents() }
        guard !events.isEmpty else { return }
        var applied = UserDefaults.standard.stringArray(forKey: Self.appliedKey) ?? []
        var newlyApplied: [String] = []
        for ev in WatchLink.unseenEvents(events.compactMap(\.object), applied: applied) {
            guard let id = ev["id"]?.stringValue else { continue }
            if ev["type"] == .string("watchStatus") {
                let health = ev["health"]?.stringValue ?? "unknown"
                let version = ev["version"]?.stringValue ?? ""
                let at = ev["at"]?.numberValue ?? (Date().timeIntervalSince1970 * 1000)
                recordWatchStatus(health: health, version: version, at: at)
                note("watchStatus <- health=\(health) version=\(version.isEmpty ? "-" : version)")
                newlyApplied.append(id)
                continue
            }
            let before = model.active?["id"]?.stringValue
            let effect = model.applyWatch(ev, timer: timer)
            let wid = ev["wid"]?.stringValue
            if let wid { cancelPendingWatchOpen(workoutId: wid) }
            let after = model.active?["id"]?.stringValue
            if case .edited(let editId) = effect, let activeWid = after {
                lastEdit = (activeWid, editId)
            }
            // A set for a workout the phone does not run is the case that lost a whole workout once.
            note("applied \(ev["type"]?.stringValue ?? "?") w=\(wid ?? "-") phone=\(before ?? "none")\(after != before ? " -> \(after ?? "none")" : "")\(wid != nil && wid != before && wid != after ? " NOT OURS" : "")")
            newlyApplied.append(id)
        }
        applied = WatchLink.recordApplied(applied, adding: newlyApplied)
        UserDefaults.standard.set(applied, forKey: Self.appliedKey)
        let ids = Set(events.compactMap { $0.object?["id"]?.stringValue })
        queue.sync { Self.writeEvents(Self.readEvents().filter { !ids.contains($0.object?["id"]?.stringValue ?? "") }) }
        send()
    }

    /// The watch asks before ending a workout it thinks was forgotten: which one runs here, and
    /// when the phone last changed it.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard message["idleCheck"] != nil else { replyHandler([:]); return }
        let d = UserDefaults.standard
        var answer: [String: Any] = [:]
        if let wid = d.string(forKey: Self.activeKey) { answer["wid"] = wid }
        if d.object(forKey: Self.activeAtKey) != nil { answer["activeAt"] = d.double(forKey: Self.activeAtKey) }
        replyHandler(answer)
    }

    /// A set's motion CSV for the rep counter, kept in Documents/motion (moved before returning:
    /// WatchConnectivity deletes the file afterwards).
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let name = file.metadata?["motion"] as? String, !name.contains("/"), !name.hasPrefix(".") else { return }
        let dir = URL.documentsDirectory.appending(path: "motion")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = dir.appending(path: name)
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.moveItem(at: file.fileURL, to: to)
        // On to the paired server (ServerSync), the way the old app sent each new file.
        Task { @MainActor in if let model = self.model { ServerSync.shared.run(model) } }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        note("activated \(activationState == .activated)\(error.map { " error: \($0.localizedDescription)" } ?? "")")
        Task { @MainActor in
            self.refreshLinkState()
            self.lastSent = nil
            self.drain()
            self.send()
            if activationState == .activated, let pending = self.pendingWatchOpen {
                // Consume before firing so a retry fires at most once.
                self.pendingWatchOpen = nil
                if pending.shouldFire(now: Date().timeIntervalSince1970, activeWorkoutId: self.model?.active?["id"]?.stringValue) {
                    self.note("retrying deferred open on watch (wid=\(pending.workoutId))")
                    self.openOnWatch(workoutId: pending.workoutId)
                }
            }
        }
    }
    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshLinkState()
            self.lastSent = nil
            self.send()
        }
    }
    func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshLinkState() }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    private static func readEvents() -> [JSONValue] {
        (try? Data(contentsOf: eventsFile)).flatMap { try? JSONDecoder().decode([JSONValue].self, from: $0) } ?? []
    }
    private static func writeEvents(_ events: [JSONValue]) {
        try? FileManager.default.createDirectory(at: eventsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(events).write(to: eventsFile, options: .atomic)
    }
}

extension AppModel {
    /// One event from the watch: into the document, then what the phone must still do.
    @discardableResult
    func applyWatch(_ ev: [String: JSONValue], timer: RestTimer?) -> WatchLink.Effect {
        // The watch started (on) or stopped recording a set: the Start set bar shows it.
        if ev["type"] == .string("recording") {
            let e = ev["entryIdx"]?.numberValue, i = ev["setIdx"]?.numberValue
            watchRecording = ev["on"] == .bool(true) && e != nil && i != nil ? WatchSet(entryIdx: Int(e!), setIdx: Int(i!), at: ev["at"]?.numberValue ?? now) : nil
            watchStart = nil
            if ev["on"] != .bool(true) { watchDone = nil }
        }
        var effect = WatchLink.Effect.none
        let (day, at, id) = (today, now, RoutineOps.newId(now: now))
        change { effect = WatchLink.apply(ev, to: &$0, today: day, now: at, newId: id, catalog: catalog) }
        if ev["type"] == .string("setStop"), let wid = ev["wid"]?.stringValue, wid != active?["id"]?.stringValue {
            scheduleFatigueModelRefresh()
        }
        switch effect {
        case .finish:
            timer?.stop()
            _ = finishWorkout()
            showWorkout = false
        case .discard:
            timer?.stop()
            discardWorkout()
            showWorkout = false
        case .rest(let endsAt):
            guard let timer, timer.end != nil, timer.kind == .rest else { return effect }
            let alerts = RestTimer.Alerts(root)
            if let endsAt, let end = timer.end {
                let sec = ((endsAt / 1000 - end.timeIntervalSince1970)).rounded()
                if sec != 0 && endsAt / 1000 > Date.now.timeIntervalSince1970 { timer.add(sec, alerts: alerts) }
            } else {
                timer.stop()
            }
        case .tick(let i, let at):
            // Start a new rest while sets remain; stop any running rest on a fresh last-set / no-rest tick.
            guard let timer else { return effect }
            switch WatchLink.tickRestAction(entries: activeEntries, entryIndex: i, restSeconds: restSeconds(after: i), now: now, tickAt: at) {
            case .start(let left):
                timer.start(left, alerts: RestTimer.Alerts(root))
            case .stop:
                if timer.kind == .rest { timer.stop() }
            case .keep:
                break
            }
        case .edited, .none:
            break
        }
        return effect
    }
}
