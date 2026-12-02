import XCTest
@testable import HexplateCore

@MainActor
final class CoachContextTests: XCTestCase {
    typealias Object = [String: JSONValue]

    private let catalog = ExerciseCatalog.builtIn

    private func exerciseId(matching predicate: (Exercise) -> Bool) -> String {
        catalog.all.first(where: predicate)!.id
    }

    func testBuildSnapshotIncludesTimezoneNutritionNilExternalIsRestAndRecentWorkouts() throws {
        let benchId = exerciseId { ($0.equipment == "barbell") && (catalog.primaryMuscle(of: $0) == "chest") }
        let today = "2026-11-26" // Thursday (weekday 4)
        let root: Object = [
            "unit": .string("kg"),
            "routines": .array([
                .object([
                    "id": .string("r-push"),
                    "name": .string("Push"),
                    "ex": .array([
                        .object(["id": .string(benchId), "sets": .number(4), "reps": .number(8)]),
                    ]),
                ]),
                .object([
                    "id": .string("r-empty"),
                    "name": .string("Empty Template"),
                    "ex": .array([]),
                ]),
            ]),
            "week": .object([
                "4": .array([.string("r-push")]),
                "5": .array([.string("r-empty")]),
            ]),
            "dayPlan": .object([:]),
            "workouts": .array([
                .object([
                    "id": .string("w1"),
                    "d": .string("2026-11-24"),
                    "start": .number(Day.noon("2026-11-24")),
                    "name": .string("Push"),
                    "routineId": .string("r-push"),
                    "entries": .array([
                        .object([
                            "id": .string(benchId),
                            "sets": .array([
                                .object(["w": .number(80), "r": .number(8), "done": .bool(true)]),
                            ]),
                        ]),
                    ]),
                ]),
                // Older than 14 days -> excluded from recentWorkouts
                .object([
                    "id": .string("w-old"),
                    "d": .string("2026-11-01"),
                    "start": .number(Day.noon("2026-11-01")),
                    "name": .string("Old"),
                    "entries": .array([]),
                ]),
            ]),
            "meals": .object([
                "m1": .object([
                    "id": .string("m1"),
                    "date": .string(today),
                    "name": .string("Lunch"),
                    "kcal": .number(600),
                    "protein": .number(45),
                    "source": .string("manual"),
                    "_ts": .number(1000),
                ]),
            ]),
        ]

        let snap = CoachContext.build(
            root: root,
            today: today,
            timezone: "Asia/Tokyo",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )

        XCTAssertEqual(snap.today, today)
        XCTAssertEqual(snap.timezone, "Asia/Tokyo")
        XCTAssertEqual(snap.scheduleMode, "week")
        XCTAssertEqual(snap.allowedOps, ["move_day", "skip", "swap_exercise", "set_sets", "add", "set_nutrition_goals", "set_week_schedule", "set_supplement", "stop_supplement"])
        XCTAssertEqual(snap.nutritionGoalsDigest, CoachContext.nutritionGoalsDigest(root))
        XCTAssertEqual(CoachContext.nutritionGoalsDigest([:]), CoachContext.nutritionGoalsDigest(["nutritionGoals": .object([:])]))
        XCTAssertNotEqual(CoachContext.nutritionGoalsDigest([:]), CoachContext.nutritionGoalsDigest(["nutritionGoals": .object(["kcal": .number(2200)])]))
        XCTAssertEqual(snap.plan.count, 15) // today ... today + 14d inclusive
        XCTAssertNil(snap.todayNutrition.external)
        XCTAssertEqual(snap.todayNutrition.hexplate.kcal, 600)
        XCTAssertEqual(snap.recentWorkouts.count, 1)
        XCTAssertEqual(snap.recentWorkouts.first?.date, "2026-11-24")

        // Day with non-empty routine is not rest; day with empty-ex routine counts as rest (N3).
        XCTAssertEqual(snap.day(for: "2026-11-26")?.isRest, false)
        XCTAssertEqual(snap.day(for: "2026-11-26")?.routineAlias, "R1")
        XCTAssertEqual(snap.day(for: "2026-11-27")?.isRest, true)

        // Byte-stable deterministic JSON encoding (Build Note 6).
        let json1 = try snap.encodedJSON()
        let json2 = try snap.encodedJSON()
        XCTAssertEqual(json1, json2)
    }

    func testLockPrecedenceActiveLoggedMultiOrphan() {
        let benchId = exerciseId { catalog.primaryMuscle(of: $0) == "chest" }
        let today = "2026-11-26" // Thu
        let root: Object = [
            "routines": .array([
                .object(["id": .string("r1"), "name": .string("Push"), "ex": .array([.object(["id": .string(benchId), "sets": .number(3)])])]),
                .object(["id": .string("r2"), "name": .string("Pull"), "ex": .array([.object(["id": .string(benchId), "sets": .number(3)])])]),
                .object([
                    "id": .string("ai-2026-11-29-x"),
                    "name": .string("Deleted Parent"),
                    "ex": .array([.object(["id": .string(benchId), "sets": .number(3)])]),
                    "aiClone": .bool(true),
                    "cloneOf": .string("r-deleted"),
                    "ephemeralDate": .string("2026-11-29"),
                ]),
            ]),
            "week": .object([
                "4": .array([.string("r1"), .string("r2")]), // active + logged + multi -> active wins
                "5": .array([.string("r1"), .string("r2")]), // logged + multi -> logged wins
                "6": .array([.string("r1"), .string("r2")]), // multi only -> multi
            ]),
            "dayPlan": .object([
                "2026-11-29": .string("ai-2026-11-29-x"), // orphan clone -> orphan
            ]),
            "active": .object(["d": .string("2026-11-26"), "id": .string("a1")]),
            "workouts": .array([
                .object(["id": .string("w1"), "d": .string("2026-11-26"), "entries": .array([])]),
                .object(["id": .string("w2"), "d": .string("2026-11-27"), "entries": .array([])]),
            ]),
        ]

        let snap = CoachContext.build(
            root: root,
            today: today,
            timezone: "UTC",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )

        XCTAssertEqual(snap.day(for: "2026-11-26")?.locked, .active)
        XCTAssertEqual(snap.day(for: "2026-11-27")?.locked, .logged)
        XCTAssertEqual(snap.day(for: "2026-11-28")?.locked, .multi)
        XCTAssertEqual(snap.day(for: "2026-11-29")?.locked, .orphan)

        // Deleting a clone's parent routine changes its resolved canonical ID and invalidates dayDigest (N2).
        var withParent = root
        var routinesWithParent = root["routines"]?.arrayValue ?? []
        routinesWithParent.append(.object([
            "id": .string("r-deleted"),
            "name": .string("Original Parent"),
            "ex": .array([.object(["id": .string(benchId), "sets": .number(3)])]),
        ]))
        withParent["routines"] = .array(routinesWithParent)
        XCTAssertNotEqual(
            CoachContext.dayDigest(withParent, date: "2026-11-29", today: today),
            CoachContext.dayDigest(root, date: "2026-11-29", today: today)
        )
    }

    func testEquipmentFilterOnVsOffAndDeterministicCandidateRanking() {
        let pushupId = exerciseId { $0.equipment == "body weight" && catalog.primaryMuscle(of: $0) == "chest" && !$0.isCardio && $0.accessories.isEmpty }
        let today = "2026-11-26"
        var root: Object = [
            "routines": .array([
                .object([
                    "id": .string("r1"),
                    "name": .string("Chest"),
                    "ex": .array([.object(["id": .string(pushupId), "sets": .number(3)])]),
                ]),
            ]),
            "week": .object(["4": .array([.string("r1")])]),
            "equipProfiles": .array([
                .object([
                    "id": .string("gym-home"),
                    "name": .string("Home"),
                    "equipment": .array([.string("dumbbell")]),
                    "accV": .number(2),
                ]),
            ]),
            "activeEquipId": .string("gym-home"),
            "equipFilterOn": .bool(true),
        ]

        let filteredSnap = CoachContext.build(
            root: root, today: today, timezone: "UTC",
            readiness: nil, readinessSignals: nil, liveExternalNutrition: nil, catalog: catalog
        )
        let filteredCandidates = filteredSnap.exerciseAliases.filter { $0.id != pushupId }
        XCTAssertLessThanOrEqual(filteredCandidates.count, CoachContext.maxCandidateExercises)
        XCTAssertFalse(filteredCandidates.isEmpty)
        let activeEq = ExerciseCatalog.equipment(of: ExerciseCatalog.activeProfile(root))
        for cand in filteredCandidates {
            if let ex = catalog[cand.id] {
                XCTAssertTrue(catalog.isAvailable(ex, with: activeEq), "Candidate \(ex.id) violates active gym equipment filter")
                XCTAssertFalse(ex.isCardio, "Cardio should not be suggested when plan has no cardio")
            }
        }

        // Turning equipFilterOn off removes equipment restriction (barbell/cable/machine candidates appear).
        root["equipFilterOn"] = .bool(false)
        let unfilteredSnap = CoachContext.build(
            root: root, today: today, timezone: "UTC",
            readiness: nil, readinessSignals: nil, liveExternalNutrition: nil, catalog: catalog
        )
        let unfilteredCandidates = unfilteredSnap.exerciseAliases.filter { $0.id != pushupId }
        XCTAssertLessThanOrEqual(unfilteredCandidates.count, CoachContext.maxCandidateExercises)
        XCTAssertTrue(unfilteredCandidates.contains { $0.equipment != nil && $0.equipment != "dumbbell" && $0.equipment != "body weight" })

        // Determinism check: building twice yields identical alias order.
        let unfilteredSnap2 = CoachContext.build(
            root: root, today: today, timezone: "UTC",
            readiness: nil, readinessSignals: nil, liveExternalNutrition: nil, catalog: catalog
        )
        XCTAssertEqual(unfilteredSnap.exerciseAliases, unfilteredSnap2.exerciseAliases)
    }

    func testRotationOnDateNoteAndDayDigestSensitivity() {
        let benchId = exerciseId { catalog.primaryMuscle(of: $0) == "chest" }
        let rowId = exerciseId { catalog.primaryMuscle(of: $0) == "upper-back" }
        let today = "2026-11-26"
        var root: Object = [
            "scheduleMode": .string("rotation"),
            "routines": .array([
                .object(["id": .string("rA"), "name": .string("A"), "ex": .array([.object(["id": .string(benchId), "sets": .number(3)])])]),
                .object(["id": .string("rB"), "name": .string("B"), "ex": .array([.object(["id": .string(rowId), "sets": .number(3)])])]),
            ]),
            "rotation": .object(["id": .string("rot1"), "sequence": .array([.string("rA"), .string("rB")])]),
            "queue": .object([
                "ids": .array([.string("rA"), .string("rB")]),
                "startsOn": .string(today),
                "since": .number(Day.noon(today) - 1000),
                "rotationId": .string("rot1"),
            ]),
            "dayPlan": .object([:]),
        ]

        let snap = CoachContext.build(
            root: root, today: today, timezone: "UTC",
            readiness: nil, readinessSignals: nil, liveExternalNutrition: nil, catalog: catalog
        )
        XCTAssertEqual(snap.scheduleMode, "rotation")
        XCTAssertFalse(snap.allowedOps.contains("move_day"))
        XCTAssertEqual(snap.rotationOnDate, today)
        XCTAssertNotNil(snap.rotationNote)
        XCTAssertEqual(snap.day(for: today)?.isQueueSession, true)

        let d0 = CoachContext.dayDigest(root, date: today, today: today)
        // Mutating dayPlan changes digest.
        root["dayPlan"] = .object([today: .string("rest")])
        let d1 = CoachContext.dayDigest(root, date: today, today: today)
        XCTAssertNotEqual(d0, d1)

        // Restoring dayPlan and mutating active changes digest.
        root["dayPlan"] = .object([:])
        root["active"] = .object(["d": .string(today)])
        let d2 = CoachContext.dayDigest(root, date: today, today: today)
        XCTAssertNotEqual(d0, d2)
    }

    func testExpandedContextWeekTemplateNutritionHistory7dBodyProfileAndBudget() throws {
        let benchId = exerciseId { ($0.equipment == "barbell") && (catalog.primaryMuscle(of: $0) == "chest") }
        let rowId = exerciseId { catalog.primaryMuscle(of: $0) == "upper-back" }
        let today = "2026-11-26" // Thu
        let root: Object = [
            "unit": .string("kg"),
            "weekStart": .number(1),
            "bwGoal": .number(75.0),
            "routines": .array([
                .object(["id": .string("r-push"), "name": .string("Push"), "ex": .array([.object(["id": .string(benchId), "sets": .number(4), "reps": .number(8)])])]),
                .object(["id": .string("r-pull"), "name": .string("Pull"), "ex": .array([.object(["id": .string(rowId), "sets": .number(4), "reps": .number(10)])])]),
            ]),
            "week": .object([
                "1": .string("r-push"), // legacy single string
                "2": .array([.string("r-pull")]),
                "3": .array([]), // empty list normalizes identically to missing
            ]),
            "bodyweight": .array([
                .object(["d": .string("2026-11-01"), "w": .number(79.5), "t": .number(1000)]),
                .object(["d": .string("2026-11-25"), "w": .number(77.2), "t": .number(2000)]),
            ]),
            "measurements": .array([
                .object([
                    "d": .string("2026-11-20"),
                    "bodyFat": .number(16.4),
                    "other": .array([.object(["id": .string("scale-muscleMass"), "value": .number(61.3)])]),
                    "note": .string("Private note must never leak"),
                ]),
            ]),
            "meals": .object([
                // Two logged days within last 7 days (2026-11-20..2026-11-26) + one deleted + one older
                "m1": .object(["id": .string("m1"), "date": .string("2026-11-25"), "name": .string("Meal A"), "kcal": .number(1800), "protein": .number(140), "carbs": .number(180), "fat": .number(50), "_ts": .number(100)]),
                "m2": .object(["id": .string("m2"), "date": .string("2026-11-26"), "name": .string("Meal B"), "kcal": .number(2200), "protein": .number(160), "carbs": .number(220), "fat": .number(70), "_ts": .number(200)]),
                "m3": .object(["id": .string("m3"), "date": .string("2026-11-24"), "name": .string("Deleted"), "kcal": .number(5000), "deleted": .bool(true), "_ts": .number(300)]),
                "m4": .object(["id": .string("m4"), "date": .string("2026-11-10"), "name": .string("Old"), "kcal": .number(4000), "_ts": .number(50)]),
            ]),
        ]

        let snap = CoachContext.build(
            root: root, today: today, timezone: "Asia/Tokyo",
            readiness: nil, readinessSignals: nil, liveExternalNutrition: nil, catalog: catalog
        )

        // weekStart & 7 ordered weekTemplate entries with weekday names and aliases
        XCTAssertEqual(snap.weekStart, 1)
        let wt = try XCTUnwrap(snap.weekTemplate)
        XCTAssertEqual(wt.count, 7)
        XCTAssertEqual(wt.map(\.weekdayName), ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"])
        XCTAssertEqual(wt[1].routineAliases, ["R1"])
        XCTAssertEqual(wt[2].routineAliases, ["R2"])
        XCTAssertEqual(wt[3].routineAliases, [])

        // weekDigest normalizes missing key, [], legacy string, and 1-element array identically.
        let normalizedEquiv: Object = [
            "week": .object([
                "1": .array([.string("r-push")]),
                "2": .string("r-pull"),
            ]),
        ]
        XCTAssertEqual(CoachContext.weekDigest(root), CoachContext.weekDigest(normalizedEquiv))
        XCTAssertEqual(CoachContext.weekDigest(root), "be5f4ca681955243") // cross-language parity with Python coach_web.week_digest
        XCTAssertEqual(snap.weekDigest, CoachContext.weekDigest(root))

        // nutritionHistory7d averages strictly over the 2 logged days (NOT divided by 7).
        let nh = try XCTUnwrap(snap.nutritionHistory7d)
        XCTAssertEqual(nh.daysLogged, 2)
        XCTAssertEqual(nh.avgKcal, 2000)
        XCTAssertEqual(nh.avgProtein, 150)
        XCTAssertEqual(nh.avgCarbs, 200)
        XCTAssertEqual(nh.avgFat, 60)

        // bodyProfile is numeric-only (zero dates, notes, or photo IDs).
        let bp = try XCTUnwrap(snap.bodyProfile)
        XCTAssertEqual(bp.latestWeightKg, 77.2)
        XCTAssertEqual(bp.weightDelta30dKg, -2.3)
        XCTAssertEqual(bp.weightGoalKg, 75.0)
        XCTAssertEqual(bp.latestBodyFatPct, 16.4)
        XCTAssertEqual(bp.latestMuscleMassKg, 61.3)

        // N2: serialized JSON context stays comfortably bounded and leaks no measurement notes.
        let encoded = try snap.encodedJSON()
        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertLessThan(encoded.count, 28_000)
        XCTAssertFalse(text.contains("Private note must never leak"))
        XCTAssertNil(snap.coachProfile)
        XCTAssertFalse(text.contains("\"coachProfile\""))

        // With coachProfile populated, Snapshot includes it with derived preferredWeekdayNames
        // while staying comfortably within the 28 KB budget.
        var withProfile = root
        CoachProfile.write(&withProfile, CoachProfile.Profile(
            personality: .encouraging,
            primaryGoal: .recomp,
            experience: .intermediate,
            weeklyDays: 4,
            preferredWeekdays: [1, 2, 4, 5],
            sessionMinutes: 60,
            focusMuscles: ["chest", "upper-back"],
            constraints: "Mild knee stiffness on deep squats"
        ))
        let snapWithProfile = CoachContext.build(
            root: withProfile, today: today, timezone: "Asia/Tokyo",
            readiness: nil, readinessSignals: nil, liveExternalNutrition: nil, catalog: catalog
        )
        let cp = try XCTUnwrap(snapWithProfile.coachProfile)
        XCTAssertEqual(cp.personality, "encouraging")
        XCTAssertEqual(cp.primaryGoal, "recomp")
        XCTAssertEqual(cp.preferredWeekdayNames, ["Mon", "Tue", "Thu", "Fri"])
        XCTAssertEqual(cp.focusMuscles, ["chest", "upper-back"])
        let encodedWithProfile = try snapWithProfile.encodedJSON()
        XCTAssertLessThan(encodedWithProfile.count, 28_000)
    }
}
