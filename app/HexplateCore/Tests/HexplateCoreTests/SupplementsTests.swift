import XCTest
@testable import HexplateCore

@MainActor
final class SupplementsTests: XCTestCase {
    typealias Object = [String: JSONValue]

    private func sharedURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HexplateCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // HexplateCore
            .deletingLastPathComponent() // app
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("shared")
            .appendingPathComponent(name)
    }

    func testSanitizeAndDigestMatchSharedParityFixtures() throws {
        let data = try Data(contentsOf: sharedURL("coach_ops_fixtures.json"))
        let rootVal = try JSONDecoder().decode(JSONValue.self, from: data)
        let parity = try XCTUnwrap(rootVal.object?["supplementParity"]?.object)

        let sanitizeCases = try XCTUnwrap(parity["sanitizeCases"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(sanitizeCases.count, 3)
        for c in sanitizeCases {
            let obj = try XCTUnwrap(c.object)
            let input = try XCTUnwrap(obj["input"]?.stringValue)
            let expected = try XCTUnwrap(obj["expected"]?.stringValue)
            XCTAssertEqual(Supplements.sanitizeText(input), expected)
        }

        let normalizeCases = try XCTUnwrap(parity["normalizeCases"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(normalizeCases.count, 3)
        for c in normalizeCases {
            let obj = try XCTUnwrap(c.object)
            let input = try XCTUnwrap(obj["input"]?.stringValue)
            let expected = try XCTUnwrap(obj["expected"]?.stringValue)
            let expectedPresetId = obj["expectedPresetId"]?.stringValue
            XCTAssertEqual(Supplements.normalizeKey(input), expected)
            XCTAssertEqual(Supplements.matchPreset(for: input)?.id, expectedPresetId)
        }

        let digestCases = try XCTUnwrap(parity["digestCases"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(digestCases.count, 2)
        for c in digestCases {
            let obj = try XCTUnwrap(c.object)
            let name = try XCTUnwrap(obj["name"]?.stringValue)
            let items = try XCTUnwrap(obj["items"])
            let expected = try XCTUnwrap(obj["expectedDigest"]?.stringValue)
            let doc: Object = ["supplements": .object(["items": items])]
            XCTAssertEqual(Supplements.digest(doc), expected, "Digest mismatch for \(name)")
        }
    }

    func testCatalogLoadsWithUniqueIdsAndAliases() {
        XCTAssertGreaterThanOrEqual(Supplements.catalog.count, 25)
        var seenIds = Set<String>()
        var seenKeys: [String: String] = [:]
        for preset in Supplements.catalog {
            XCTAssertTrue(seenIds.insert(preset.id).inserted, "Duplicate preset id: \(preset.id)")
            XCTAssertFalse(preset.en.isEmpty)
            XCTAssertFalse(preset.zh.isEmpty)
            XCTAssertFalse(preset.ja.isEmpty)
            let keys = [preset.id, preset.en, preset.zh, preset.ja] + preset.aliases
            for key in keys {
                let norm = Supplements.normalizeKey(key)
                XCTAssertFalse(norm.isEmpty)
                if let prev = seenKeys[norm] {
                    XCTAssertEqual(prev, preset.id, "Alias '\(key)' collides between '\(prev)' and '\(preset.id)'")
                } else {
                    seenKeys[norm] = preset.id
                }
            }
        }
    }

    func testDisplayNameFourStepResolutionAndUnknownFieldPassthrough() throws {
        let creatinePreset = try XCTUnwrap(Supplements.preset(for: "creatine"))
        let wheyPreset = try XCTUnwrap(Supplements.preset(for: "whey_protein"))

        // 1. Explicit bilingual fields win for their language.
        let customZh = "\u{8591}\u{9EC3}\u{7D20}"
        let customItem = Supplements.Item(
            id: "sup-custom",
            name: "Curcumin",
            nameEn: "Curcumin",
            nameZh: customZh,
            kind: .other,
            startedOn: "2026-12-01"
        )
        XCTAssertEqual(customItem.displayName(language: "en"), "Curcumin")
        XCTAssertEqual(customItem.displayName(language: "zh"), customZh)
        XCTAssertEqual(customItem.displayName(language: "zh-Hant"), customZh)

        // 2. Preset id resolves localized EN/ZH names.
        let presetItem = Supplements.Item(
            id: "sup-preset",
            presetId: "creatine",
            name: creatinePreset.en,
            kind: .performance,
            startedOn: "2026-12-01"
        )
        XCTAssertEqual(presetItem.displayName(language: "en"), creatinePreset.en)
        XCTAssertEqual(presetItem.displayName(language: "zh"), creatinePreset.zh)

        // 3. Legacy item (no presetId, no nameEn, no nameZh) auto-matches alias across languages.
        let legacyProtein = Supplements.Item(
            id: "sup-legacy",
            name: "\u{86CB}\u{767D}\u{8CEA}",
            kind: .macro,
            kcal: 120,
            protein: 24,
            startedOn: "2026-12-01"
        )
        XCTAssertEqual(legacyProtein.displayName(language: "en"), wheyPreset.en)
        XCTAssertEqual(legacyProtein.displayName(language: "zh"), wheyPreset.zh)

        // 4. Intentional manual Custom item stored with nameEn is NOT overridden by alias match.
        let intentionalCustom = Supplements.Item(
            id: "sup-custom-protein",
            name: "Protein",
            nameEn: "Protein",
            kind: .macro,
            kcal: 110,
            protein: 20,
            startedOn: "2026-12-01"
        )
        XCTAssertEqual(intentionalCustom.displayName(language: "en"), "Protein")
        XCTAssertEqual(intentionalCustom.displayName(language: "zh"), "Protein")

        // R2: Unknown per-item keys survive CoachOps.apply and manual edits untouched.
        let catalog = ExerciseCatalog(exercises: [])
        let today = "2026-12-10"
        var root: Object = [
            "unit": .string("kg"),
            "routines": .array([]),
            "supplements": .object([
                "items": .array([
                    .object([
                        "id": .string("sup-fut"),
                        "presetId": .string("creatine"),
                        "name": .string(creatinePreset.en),
                        "dose": .number(5),
                        "unit": .string("g"),
                        "kind": .string("performance"),
                        "startedOn": .string("2026-12-01"),
                        "addedOn": .string("2026-12-01"),
                        "futureField": .string("v2-keep"),
                    ])
                ])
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
        let preview = try CoachOps.preview(
            ops: [.setSupplement(
                id: "sup-fut",
                name: creatinePreset.en,
                dose: nil,
                unit: nil,
                kind: .performance,
                kcal: nil,
                protein: nil,
                carbs: nil,
                fat: nil,
                startedOn: nil,
                note: "With breakfast",
                reason: "Add note"
            )],
            snapshot: snap,
            root: root,
            today: today,
            catalog: catalog
        )
        var tokens: [String: String] = [:]
        _ = try CoachOps.apply(
            preview,
            to: &root,
            currentToday: today,
            acceptToken: "tok-fut",
            acceptedAt: 1000,
            appliedTokens: &tokens
        )
        let savedObj = try XCTUnwrap(root["supplements"]?.object?["items"]?.arrayValue?.first?.object)
        XCTAssertEqual(savedObj["futureField"], .string("v2-keep"))
        XCTAssertEqual(savedObj["note"], .string("With breakfast"))
    }

    func testJapaneseNamesDisplayMatchAndDeduplicate() throws {
        let creatine = try XCTUnwrap(Supplements.preset(for: "creatine"))
        XCTAssertEqual(Supplements.lang("ja-JP"), "ja")
        XCTAssertEqual(Supplements.lang("zh-Hant"), "zh")
        XCTAssertEqual(Supplements.lang("en"), "en")

        // Preset names resolve per language; the Japanese name matches its preset.
        let presetItem = Supplements.Item(id: "sup-p", presetId: "creatine", name: creatine.en, kind: .performance, startedOn: "2026-12-01")
        XCTAssertEqual(presetItem.displayName(language: "ja"), creatine.ja)
        XCTAssertEqual(Supplements.matchPreset(for: creatine.ja)?.id, "creatine")

        // Custom text typed in Japanese lands in nameJa and shows only in Japanese.
        let customJa = "\u{30AF}\u{30EB}\u{30AF}\u{30DF}\u{30F3}" // curcumin, in katakana
        var root: Object = ["unit": .string("kg")]
        let res = try Supplements.upsertManual(&root, name: customJa, kind: .other, startedOn: "2026-12-01", today: "2026-12-01", language: "ja")
        guard case .added(let item) = res else { return XCTFail("expected .added, got \(res)") }
        XCTAssertEqual(item.nameJa, customJa)
        XCTAssertNil(item.nameEn)
        XCTAssertEqual(item.displayName(language: "ja"), customJa)
        XCTAssertEqual(Supplements.items(root).first?.nameJa, customJa) // survives the JSON round trip

        // A second entry with the same Japanese name, or the preset by its Japanese name, is a duplicate.
        XCTAssertThrowsError(try Supplements.upsertManual(&root, name: "Curcumin", nameJa: customJa, kind: .other, startedOn: "2026-12-01", today: "2026-12-01"))
        _ = try Supplements.upsertManual(&root, presetId: "creatine", name: creatine.en, kind: .performance, startedOn: "2026-12-01", today: "2026-12-01")
        XCTAssertThrowsError(try Supplements.upsertManual(&root, name: creatine.ja, kind: .performance, startedOn: "2026-12-01", today: "2026-12-01", language: "ja"))
    }

    func testManualCRUDAddEditSplitImmutablePresetStopAndDelete() throws {
        var root: Object = ["unit": .string("kg")]
        let day1 = "2026-12-01"
        let day2 = "2026-12-10"

        // Manual preset add stores canonical EN name + presetId.
        let addRes = try Supplements.upsertManual(
            &root,
            presetId: "whey_isolate",
            name: "ignored",
            dose: 30,
            unit: .g,
            kind: .macro,
            kcal: 120,
            protein: 25,
            carbs: 2,
            fat: 1,
            startedOn: "2026-11-20",
            note: "Post-workout",
            today: day1,
            language: "zh",
            makeId: { "sup-m1" }
        )
        guard case .added(let whey) = addRes else {
            return XCTFail("Expected .added")
        }
        XCTAssertEqual(whey.id, "sup-m1")
        XCTAssertEqual(whey.presetId, "whey_isolate")
        XCTAssertEqual(whey.name, "Whey isolate")
        XCTAssertEqual(whey.addedOn, day1)

        // Changing presetId on edit is rejected (R5).
        XCTAssertThrowsError(try Supplements.upsertManual(
            &root,
            existingId: "sup-m1",
            presetId: "creatine",
            name: "Creatine monohydrate",
            dose: 5,
            unit: .g,
            kind: .performance,
            startedOn: day1,
            today: day2
        )) { err in
            XCTAssertEqual(err as? Supplements.ManualError, .cannotChangePreset)
        }

        // Editing dose on a later day (addedOn < today) auto-splits cleanly (R3, N4).
        let splitRes = try Supplements.upsertManual(
            &root,
            existingId: "sup-m1",
            presetId: "whey_isolate",
            name: "Whey isolate",
            dose: 40,
            unit: .g,
            kind: .macro,
            kcal: 160,
            protein: 33,
            carbs: 2,
            fat: 1,
            startedOn: "2026-11-20",
            note: nil,
            today: day2,
            makeId: { "sup-m2" }
        )
        guard case .split(let stopped, let added) = splitRes else {
            return XCTFail("Expected .split")
        }
        XCTAssertEqual(stopped.id, "sup-m1")
        XCTAssertEqual(stopped.stoppedOn, day2)
        XCTAssertEqual(added.id, "sup-m2")
        XCTAssertEqual(added.presetId, "whey_isolate")
        XCTAssertEqual(added.note, nil) // manual edit can clear note

        // Manual stop keeps history; manual delete removes outright.
        let stoppedNow = try Supplements.stopManual(&root, id: "sup-m2", today: day2)
        XCTAssertEqual(stoppedNow.stoppedOn, day2)
        XCTAssertEqual(Supplements.items(root).count, 2)

        XCTAssertTrue(Supplements.deleteManual(&root, id: "sup-m2"))
        XCTAssertEqual(Supplements.items(root).map(\.id), ["sup-m1"])
    }

    func testCountingContractAddedOnGuardAndSeriesRules() {
        let whey = Supplements.Item(
            id: "sup-00000001",
            name: "Whey Isolate",
            dose: 30,
            unit: .g,
            kind: .macro,
            kcal: 120,
            protein: 25,
            carbs: 2,
            fat: 1,
            startedOn: "2026-11-10",
            addedOn: "2026-11-24",
            stoppedOn: nil
        )
        let creatine = Supplements.Item(
            id: "sup-00000002",
            name: "Creatine monohydrate",
            dose: 5,
            unit: .g,
            kind: .performance,
            startedOn: "2026-11-10",
            addedOn: "2026-11-10",
            stoppedOn: nil
        )
        var root: Object = [
            "supplements": Supplements.encoded([whey, creatine]),
        ]
        // Meal logged on 2026-11-23 (before addedOn) and 2026-11-25 (on/after addedOn).
        _ = Nutrition.upsertMeal(&root, Nutrition.Meal(id: "m1", date: "2026-11-23", name: "Lunch", kcal: 600, protein: 40, carbs: 60, fat: 20, ts: 1))
        _ = Nutrition.upsertMeal(&root, Nutrition.Meal(id: "m2", date: "2026-11-25", name: "Lunch", kcal: 600, protein: 40, carbs: 60, fat: 20, ts: 2))

        // Before addedOn: startedOn is earlier for correlation, but macro counting starts at max(startedOn, addedOn).
        XCTAssertTrue(whey.isActive(on: "2026-11-23"))
        XCTAssertFalse(whey.countsMacros(on: "2026-11-23"))
        XCTAssertEqual(Supplements.macros(root, on: "2026-11-23"), .zero)

        // Today (2026-11-26) has 0 meals, yet dailyTotals includes active macro supplements (R4).
        let todayTotals = Nutrition.dailyTotals(root, day: "2026-11-26", external: Nutrition.Macros(kcal: 100, protein: 10, carbs: 10, fat: 2))
        XCTAssertEqual(todayTotals.mealCount, 0)
        XCTAssertEqual(todayTotals.hexplate, .zero)
        XCTAssertEqual(todayTotals.supplements.protein, 25)
        XCTAssertEqual(todayTotals.total.protein, 35)
        XCTAssertEqual(todayTotals.total.kcal, 220)

        // dailySeries only includes days with meals/external (no fabricated meal-less days), and adds supplements on eligible days.
        let series = Nutrition.dailySeries(root, period: .week, today: "2026-11-26")
        XCTAssertEqual(series.map(\.day), ["2026-11-23", "2026-11-25"])
        XCTAssertEqual(series[0].supplements, .zero)
        XCTAssertEqual(series[0].total.protein, 40)
        XCTAssertEqual(series[1].supplements.protein, 25)
        XCTAssertEqual(series[1].total.protein, 65)
    }

    func testCoachOpsAddSplitStopSwitchPruneCapDigestAndUndo() throws {
        let catalog = ExerciseCatalog(exercises: [])
        let today = "2026-12-02"
        var root: Object = [
            "unit": .string("kg"),
            "routines": .array([]),
        ]

        // 1. Add Whey + Creatine with deterministic IDs.
        var counter = 0
        let genId: () -> String = {
            counter += 1
            return String(format: "sup-%08x", counter)
        }
        let snap1 = CoachContext.build(
            root: root,
            today: today,
            timezone: "UTC",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )
        let addOps: [CoachOps.Op] = [
            .setSupplement(
                id: nil,
                name: "Whey Isolate",
                dose: 30,
                unit: .g,
                kind: .macro,
                kcal: 120,
                protein: 25,
                carbs: 2,
                fat: 1,
                startedOn: "2026-11-20",
                note: "Post-workout",
                reason: "Daily protein"
            ),
            .setSupplement(
                id: nil,
                name: "Creatine monohydrate",
                dose: 5,
                unit: .g,
                kind: .performance,
                kcal: nil,
                protein: nil,
                carbs: nil,
                fat: nil,
                startedOn: "2026-11-15",
                note: nil,
                reason: "Daily creatine"
            ),
        ]
        let preview1 = try CoachOps.preview(
            ops: addOps,
            snapshot: snap1,
            root: root,
            today: today,
            catalog: catalog,
            supplementId: genId
        )
        XCTAssertEqual(preview1.supplementsDiff?.changes.count, 2)
        XCTAssertEqual(preview1.expectedDigests[CoachContext.supplementsDigestKey], snap1.supplementsDigest)

        // Stale digest guard on apply (R1).
        var tampered = root
        tampered["supplements"] = Supplements.encoded([
            Supplements.Item(id: "sup-other", name: "Fish oil", kind: .other, startedOn: today, addedOn: today)
        ])
        var tokens: [String: String] = [:]
        XCTAssertThrowsError(try CoachOps.apply(
            preview1,
            to: &tampered,
            currentToday: today,
            acceptToken: "tok-stale",
            acceptedAt: 1000,
            appliedTokens: &tokens
        )) { err in
            XCTAssertEqual((err as? CoachOps.ValidationError)?.code, "stale_plan")
        }

        // Clean apply + undo restores concrete {"items": []} when before == nil (N1, R6).
        let undo1 = try XCTUnwrap(CoachOps.apply(
            preview1,
            to: &root,
            currentToday: today,
            acceptToken: "tok-1",
            acceptedAt: 1000,
            appliedTokens: &tokens
        ))
        XCTAssertTrue(undo1.touchedSupplements)
        XCTAssertEqual(Supplements.items(root).map(\.id), ["sup-00000001", "sup-00000002"])
        XCTAssertEqual(Supplements.items(root)[0].addedOn, today)
        XCTAssertEqual(Supplements.items(root)[0].startedOn, "2026-11-20")

        var undoCopy = root
        let outcomeRestored = AIUndo.apply(undo1, to: &undoCopy, today: today)
        XCTAssertTrue(outcomeRestored.restoredSupplements)
        XCTAssertFalse(outcomeRestored.skippedSupplements)
        XCTAssertEqual(undoCopy["supplements"], .object(["items": .array([])]))

        // Undo skips when supplements changed after Accept (R6).
        var mutatedCopy = root
        mutatedCopy["supplements"] = Supplements.encoded([
            Supplements.Item(id: "sup-edited", name: "Magnesium", kind: .micronutrient, startedOn: today, addedOn: today)
        ])
        let outcomeSkipped = AIUndo.apply(undo1, to: &mutatedCopy, today: today)
        XCTAssertFalse(outcomeSkipped.restoredSupplements)
        XCTAssertTrue(outcomeSkipped.skippedSupplements)

        // 2. Auto-split when dose/macros change on a later day (addedOn < today) (R3) + 180d prune inside apply (R6).
        let laterDay = "2026-12-10"
        var rootWithOld = root
        var items = Supplements.items(rootWithOld)
        items.append(Supplements.Item(
            id: "sup-ancient",
            name: "Old BCAA",
            kind: .other,
            startedOn: "2026-01-01",
            addedOn: "2026-01-01",
            stoppedOn: "2026-05-01" // > 180 days before 2026-12-10
        ))
        rootWithOld["supplements"] = Supplements.encoded(items)
        let snap2 = CoachContext.build(
            root: rootWithOld,
            today: laterDay,
            timezone: "UTC",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )
        let splitOps: [CoachOps.Op] = [
            .setSupplement(
                id: "sup-00000001",
                name: "Whey Isolate",
                dose: 40,
                unit: .g,
                kind: .macro,
                kcal: 160,
                protein: 33,
                carbs: 3,
                fat: 1.5,
                startedOn: nil,
                note: nil,
                reason: "Increased dose"
            )
        ]
        let preview2 = try CoachOps.preview(
            ops: splitOps,
            snapshot: snap2,
            root: rootWithOld,
            today: laterDay,
            catalog: catalog,
            supplementId: genId
        )
        XCTAssertEqual(preview2.supplementsDiff?.changes.first?.action, .split)
        XCTAssertEqual(preview2.supplementsDiff?.changes.first?.replacedId, "sup-00000001")
        let undo2 = try XCTUnwrap(CoachOps.apply(
            preview2,
            to: &rootWithOld,
            currentToday: laterDay,
            acceptToken: "tok-2",
            acceptedAt: 2000,
            appliedTokens: &tokens
        ))
        let afterItems = Supplements.items(rootWithOld)
        XCTAssertFalse(afterItems.contains(where: { $0.id == "sup-ancient" })) // pruned inside apply
        let oldWhey = try XCTUnwrap(afterItems.first(where: { $0.id == "sup-00000001" }))
        XCTAssertEqual(oldWhey.stoppedOn, laterDay)
        let newWhey = try XCTUnwrap(afterItems.first(where: { $0.id == "sup-00000003" }))
        XCTAssertEqual(newWhey.dose, 40)
        XCTAssertEqual(newWhey.startedOn, laterDay)
        XCTAssertEqual(newWhey.addedOn, laterDay)
        // Undo restores pre-split + pre-prune list cleanly because prune happened inside apply.
        let outcome2 = AIUndo.apply(undo2, to: &rootWithOld, today: laterDay)
        XCTAssertTrue(outcome2.restoredSupplements)
        XCTAssertTrue(Supplements.items(rootWithOld).contains(where: { $0.id == "sup-ancient" }))

        // 3. 30-item cap error (N2).
        var cappedRoot: Object = ["unit": .string("kg"), "routines": .array([])]
        let thirty = (1...30).map { i in
            Supplements.Item(id: "sup-cap-\(i)", name: "Item \(i)", kind: .other, startedOn: today, addedOn: today)
        }
        cappedRoot["supplements"] = Supplements.encoded(thirty)
        let capSnap = CoachContext.build(
            root: cappedRoot,
            today: today,
            timezone: "UTC",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )
        XCTAssertThrowsError(try CoachOps.preview(
            ops: [.setSupplement(id: nil, name: "Item 31", dose: nil, unit: nil, kind: .other, kcal: nil, protein: nil, carbs: nil, fat: nil, startedOn: nil, note: nil, reason: nil)],
            snapshot: capSnap,
            root: cappedRoot,
            today: today,
            catalog: catalog
        )) { err in
            XCTAssertEqual((err as? CoachOps.ValidationError)?.code, "supplement_cap_exceeded")
        }
    }

    func testCoachContextBodyProfileAndSupplementsRelativeDaysOnly() {
        let catalog = ExerciseCatalog(exercises: [])
        let today = "2026-12-02"
        var root: Object = [
            "unit": .string("kg"),
            "routines": .array([]),
            "bodyweight": .array([
                .object(["d": .string("2026-11-15"), "w": .number(70.0), "t": .number(1)]),
                .object(["d": .string("2026-12-01"), "w": .number(71.4), "t": .number(2)]),
            ]),
            "supplements": Supplements.encoded([
                Supplements.Item(id: "sup-1", name: "Creatine", dose: 5, unit: .g, kind: .performance, startedOn: "2026-11-18", addedOn: "2026-11-18"),
                Supplements.Item(id: "sup-2", name: "Old Pre", dose: 1, unit: .scoop, kind: .other, startedOn: "2026-08-01", addedOn: "2026-08-01", stoppedOn: "2026-08-15"),
            ]),
        ]
        BodyData.saveMeasurements(&root, day: "2026-11-15", at: 1, [
            "bodyFat": 15.0,
            "scale-fatMass": 10.5,
            "scale-muscle": 33.2,
            "scale-water": 41.0,
        ], fields: BodyData.compositionFields)
        BodyData.saveMeasurements(&root, day: "2026-12-01", at: 2, [
            "bodyFat": 14.8,
            "scale-fatMass": 10.6,
            "scale-muscle": 33.9,
            "scale-water": 42.3,
        ], fields: BodyData.compositionFields)

        let snap = CoachContext.build(
            root: root,
            today: today,
            timezone: "UTC",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: catalog
        )
        XCTAssertEqual(snap.supplements?.count, 1) // Old Pre stopped > 90d ago omitted
        XCTAssertEqual(snap.supplements?.first?.startedDaysAgo, 14)
        XCTAssertEqual(snap.supplements?.first?.active, true)

        XCTAssertEqual(snap.bodyProfile?.latestWaterKg, 42.3)
        XCTAssertEqual(snap.bodyProfile?.waterDelta30dKg, 1.3)
        XCTAssertEqual(snap.bodyProfile?.latestSkeletalMuscleKg, 33.9)
        XCTAssertEqual(snap.bodyProfile?.skeletalMuscleDelta30dKg, 0.7)
        XCTAssertEqual(snap.bodyProfile?.latestFatMassKg, 10.6)
        XCTAssertEqual(snap.bodyProfile?.fatMassDelta30dKg, 0.1)
        XCTAssertEqual(snap.bodyProfile?.recentScans?.count, 2)
        XCTAssertEqual(snap.bodyProfile?.recentScans?.first?.daysAgo, 1) // newest first
        XCTAssertEqual(snap.bodyProfile?.recentScans?.last?.daysAgo, 17)
    }

    func testHexMergeConcurrentSupplementsResolvesToNewerEditedStamp() throws {
        let base: Object = [
            "workouts": .array([]),
            "routines": .array([]),
            "_ts": .number(1000),
        ]
        var local = base
        local["supplements"] = Supplements.encoded([
            Supplements.Item(id: "sup-local", name: "Creatine", dose: 5, unit: .g, kind: .performance, startedOn: "2026-12-01", addedOn: "2026-12-01")
        ])
        _ = SyncStamps.stampChange(prev: base, next: &local, wall: 2000)

        var server = base
        server["supplements"] = Supplements.encoded([
            Supplements.Item(id: "sup-server", name: "Whey", dose: 30, unit: .g, kind: .macro, kcal: 120, protein: 25, startedOn: "2026-12-01", addedOn: "2026-12-01")
        ])
        _ = SyncStamps.stampChange(prev: base, next: &server, wall: 3000)

        let merged = try HexMerge.merge(local, server, now: 4000)
        let mergedIds = Supplements.items(merged).map(\.id)
        XCTAssertEqual(mergedIds, ["sup-server"])
    }

    func testPartialUpdateByIdPreservesOmittedFieldsForNoteOnlyAndMacroDoseSplit() throws {
        let catalog = ExerciseCatalog(exercises: [])
        let today = "2026-12-10"
        let root: Object = [
            "unit": .string("kg"),
            "routines": .array([]),
            "supplements": Supplements.encoded([
                Supplements.Item(
                    id: "sup-creatine",
                    name: "Creatine monohydrate",
                    dose: 5,
                    unit: .g,
                    kind: .performance,
                    startedOn: "2026-11-15",
                    addedOn: "2026-11-15"
                ),
                Supplements.Item(
                    id: "sup-whey",
                    name: "Whey Isolate",
                    dose: 30,
                    unit: .g,
                    kind: .macro,
                    kcal: 120,
                    protein: 25,
                    carbs: 2,
                    fat: 1,
                    startedOn: "2026-11-20",
                    addedOn: "2026-11-20",
                    note: "Post-workout"
                ),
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

        // 1. Note-only update omits dose/unit -> in-place update preserving id, dose, unit, startedOn.
        let noteOp: [CoachOps.Op] = [
            .setSupplement(
                id: "sup-creatine",
                name: "Creatine monohydrate",
                dose: nil,
                unit: nil,
                kind: .performance,
                kcal: nil,
                protein: nil,
                carbs: nil,
                fat: nil,
                startedOn: nil,
                note: "With breakfast",
                reason: "Updated timing note"
            )
        ]
        let notePreview = try CoachOps.preview(
            ops: noteOp,
            snapshot: snap,
            root: root,
            today: today,
            catalog: catalog,
            supplementId: { "sup-unused" }
        )
        XCTAssertEqual(notePreview.supplementsDiff?.changes.count, 1)
        let noteChange = try XCTUnwrap(notePreview.supplementsDiff?.changes.first)
        XCTAssertEqual(noteChange.action, .update)
        XCTAssertEqual(noteChange.itemId, "sup-creatine")
        XCTAssertEqual(noteChange.after.dose, 5)
        XCTAssertEqual(noteChange.after.unit, .g)
        XCTAssertEqual(noteChange.after.startedOn, "2026-11-15")
        XCTAssertEqual(noteChange.after.note, "With breakfast")

        // 2. Macro item dose-only update omits macros & note -> auto-split preserving macros & note.
        let doseOp: [CoachOps.Op] = [
            .setSupplement(
                id: "sup-whey",
                name: "Whey Isolate",
                dose: 40,
                unit: .g,
                kind: .macro,
                kcal: nil,
                protein: nil,
                carbs: nil,
                fat: nil,
                startedOn: nil,
                note: nil,
                reason: "Increased scoop size"
            )
        ]
        let dosePreview = try CoachOps.preview(
            ops: doseOp,
            snapshot: snap,
            root: root,
            today: today,
            catalog: catalog,
            supplementId: { "sup-whey-v2" }
        )
        XCTAssertEqual(dosePreview.supplementsDiff?.changes.count, 1)
        let doseChange = try XCTUnwrap(dosePreview.supplementsDiff?.changes.first)
        XCTAssertEqual(doseChange.action, .split)
        XCTAssertEqual(doseChange.itemId, "sup-whey-v2")
        XCTAssertEqual(doseChange.replacedId, "sup-whey")
        XCTAssertEqual(doseChange.after.dose, 40)
        XCTAssertEqual(doseChange.after.unit, .g)
        XCTAssertEqual(doseChange.after.kcal, 120)
        XCTAssertEqual(doseChange.after.protein, 25)
        XCTAssertEqual(doseChange.after.carbs, 2)
        XCTAssertEqual(doseChange.after.fat, 1)
        XCTAssertEqual(doseChange.after.note, "Post-workout")
    }
}
