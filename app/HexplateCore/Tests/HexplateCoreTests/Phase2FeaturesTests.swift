import Foundation
import Testing
@testable import HexplateCore

@Suite("Phase 2 — Routine Folders, Archive & Coach/Watch Parity")
struct Phase2FeaturesTests {

    private func loadArchiveFixture() throws -> [[String: JSONValue]] {
        let url = try #require(Bundle.module.url(forResource: "archive-cases", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        let cases = root.object?["cases"]?.arrayValue?.compactMap(\.object)
        return try #require(cases)
    }

    @Test("Archive parity fixture matches Python mcp_write.set_routine_archived")
    func archiveParityFixture() throws {
        let cases = try loadArchiveFixture()
        #expect(cases.count >= 6)
        for c in cases {
            let name = c["name"]?.stringValue ?? "unnamed"
            let today = try #require(c["today"]?.stringValue)
            let routineId = try #require(c["routineId"]?.stringValue)
            let archived = c["archived"] == .bool(true)
            let expectedOk = c["expectedOk"] == .bool(true)
            var state = try #require(c["input"]?.object)
            let expected = try #require(c["expected"]?.object)

            let ok = RoutineOps.setRoutineArchived(&state, id: routineId, archived: archived, today: today)
            #expect(ok == expectedOk, "case \(name): expected ok=\(expectedOk), got \(ok)")
            #expect(state == expected, "case \(name): resulting state mismatch")
        }
    }

    @Test("Folder CRUD, caps, and deleteFolder keeps routines as Unfiled")
    func folderCrud() {
        var s: RoutineOps.Object = [
            "routines": .array([
                .object(["id": .string("r1"), "name": .string("Push"), "ex": .array([])]),
                .object(["id": .string("r2"), "name": .string("Pull"), "ex": .array([])]),
            ]),
        ]

        // Create & trim
        let f1 = RoutineOps.createFolder(&s, name: "  Hypertrophy  ", id: "f1")
        #expect(f1 == RoutineOps.RoutineFolder(id: "f1", name: "Hypertrophy"))
        let f2 = RoutineOps.createFolder(&s, name: "Strength", id: "f2")
        #expect(f2 == RoutineOps.RoutineFolder(id: "f2", name: "Strength"))
        // Blank or duplicate id rejected
        #expect(RoutineOps.createFolder(&s, name: "   ", id: "f3") == nil)
        #expect(RoutineOps.createFolder(&s, name: "Dup", id: "f1") == nil)

        // Rename & reorder
        #expect(RoutineOps.renameFolder(&s, id: "f1", name: "PPL Split"))
        #expect(RoutineOps.folders(s).map(\.name) == ["PPL Split", "Strength"])
        RoutineOps.moveFolders(&s, from: IndexSet(integer: 1), to: 0)
        #expect(RoutineOps.folders(s).map(\.id) == ["f2", "f1"])

        // Assign folder & reject unknown folder id
        RoutineOps.setRoutineFolder(&s, routineId: "r1", folderId: "f1")
        RoutineOps.setRoutineFolder(&s, routineId: "r2", folderId: "does-not-exist")
        let routinesAfterAssign = (s["routines"]?.arrayValue ?? []).compactMap(\.object)
        #expect(RoutineOps.folderId(routinesAfterAssign[0], in: s) == "f1")
        #expect(RoutineOps.folderId(routinesAfterAssign[1], in: s) == nil)

        // Delete folder: routine stays alive and becomes Unfiled
        RoutineOps.deleteFolder(&s, id: "f1")
        #expect(RoutineOps.folders(s).map(\.id) == ["f2"])
        let routinesAfterDelete = (s["routines"]?.arrayValue ?? []).compactMap(\.object)
        #expect(routinesAfterDelete.count == 2)
        #expect(routinesAfterDelete[0]["folderId"] == nil)
        #expect(RoutineOps.folderId(routinesAfterDelete[0], in: s) == nil)
    }

    @Test("Concurrent delete-vs-move sync merge falls back safely to Unfiled")
    func concurrentDeleteVsMoveMerge() throws {
        let base: RoutineOps.Object = [
            "routineFolders": .array([.object(["id": .string("f1"), "name": .string("Block A")])]),
            "routines": .array([
                .object(["id": .string("r1"), "name": .string("Push"), "ex": .array([]), "_ts": .number(1000)]),
                .object(["id": .string("r2"), "name": .string("Pull"), "ex": .array([]), "_ts": .number(1000)]),
            ]),
            "edited": .object(["routineFolders": .number(1000)]),
            "_ts": .number(1000),
        ]

        // Device A deletes folder f1 at t = 2000
        var devA = base
        RoutineOps.deleteFolder(&devA, id: "f1")
        let tsA = SyncStamps.stampChange(prev: base, next: &devA, wall: 2000)
        devA["_ts"] = .number(tsA)

        // Device B moves r2 into f1 at t = 2100 (without knowing f1 was deleted)
        var devB = base
        RoutineOps.setRoutineFolder(&devB, routineId: "r2", folderId: "f1")
        let tsB = SyncStamps.stampChange(prev: base, next: &devB, wall: 2100)
        devB["_ts"] = .number(tsB)

        let merged = try HexMerge.merge(devA, devB)
        #expect(RoutineOps.folders(merged).isEmpty)

        // Even though r2 carries dangling folderId="f1", RoutineOps.folderId resolves it to nil (Unfiled)
        let r2 = (merged["routines"]?.arrayValue ?? []).compactMap(\.object).first { $0["id"] == .string("r2") }!
        #expect(RoutineOps.folderId(r2, in: merged) == nil)
    }

    @Test("moveRoutines reorders visible subset while preserving clones, archived, and other folders")
    func moveRoutinesIndexSafe() {
        var s: RoutineOps.Object = [
            "routines": .array([
                .object(["id": .string("rA"), "name": .string("A"), "folderId": .string("f1")]),
                .object(["id": .string("clone1"), "name": .string("A clone"), "aiClone": .bool(true)]),
                .object(["id": .string("rB"), "name": .string("B"), "folderId": .string("f2")]),
                .object(["id": .string("rC"), "name": .string("C"), "archived": .bool(true)]),
                .object(["id": .string("rD"), "name": .string("D"), "folderId": .string("f1")]),
            ]),
        ]

        RoutineOps.moveRoutines(&s, visibleIds: ["rA", "rD"], from: IndexSet(integer: 1), to: 0)
        let ids = (s["routines"]?.arrayValue ?? []).compactMap { $0.object?["id"]?.stringValue }
        #expect(ids == ["rD", "clone1", "rB", "rC", "rA"])
    }

    @Test("copyRoutine strips archived marker")
    func copyRoutineStripsArchived() {
        let orig: RoutineOps.Object = [
            "id": .string("r1"),
            "name": .string("Push"),
            "archived": .bool(true),
            "folderId": .string("f1"),
            "ex": .array([]),
        ]
        let copy = RoutineOps.copyRoutine(orig, newId: "r2")
        #expect(copy["id"] == .string("r2"))
        #expect(copy["archived"] == nil)
        #expect(copy["folderId"] == .string("f1"))
    }

    @Test("WatchLink.ready excludes archived routines from others")
    func watchLinkExcludesArchived() {
        let s: RoutineOps.Object = [
            "routines": .array([
                .object(["id": .string("r1"), "name": .string("Active"), "ex": .array([.object(["id": .string("0025"), "sets": .number(3), "reps": .number(8)])])]),
                .object(["id": .string("r2"), "name": .string("Archived"), "archived": .bool(true), "ex": .array([.object(["id": .string("0025"), "sets": .number(3), "reps": .number(8)])])]),
            ]),
        ]
        let ready = WatchLink.ready(s, today: "2026-12-10", catalog: .builtIn).object
        let others = ready?["others"]?.arrayValue ?? []
        let rids = others.flatMap { ($0.object?["routineIds"]?.arrayValue ?? []).compactMap(\.stringValue) }
        #expect(rids == ["r1"])
    }

    @MainActor
    @Test("CoachContext excludes archived routines and CoachOps rejects post-snapshot archived IDs")
    func coachExcludesAndRejectsArchived() {
        let today = "2026-12-10"
        var root: RoutineOps.Object = [
            "unit": .string("kg"),
            "routines": .array([
                .object(["id": .string("r1"), "name": .string("Push"), "ex": .array([.object(["id": .string("0025"), "sets": .number(3), "reps": .number(8)])])]),
                .object(["id": .string("r2"), "name": .string("Old Legs"), "archived": .bool(true), "ex": .array([.object(["id": .string("0043"), "sets": .number(3), "reps": .number(8)])])]),
            ]),
            "week": .object(["1": .array([.string("r1")])]),
        ]

        let snap = CoachContext.build(
            root: root,
            today: today,
            timezone: "UTC",
            readiness: nil,
            readinessSignals: nil,
            liveExternalNutrition: nil,
            catalog: .builtIn
        )
        #expect(snap.routineAliases.map(\.id) == ["r1"])

        // Build snapshot while r1 is active, then archive r1 in live root and verify CoachOps.preview rejects it.
        RoutineOps.setRoutineArchived(&root, id: "r1", archived: true, today: today)
        let op = CoachOps.Op.setWeekSchedule(
            days: [CoachOps.WeekdayRoutines(weekday: 1, routineIds: ["r1"])],
            clearFutureOverrides: false,
            reason: "Schedule Push"
        )
        #expect(throws: CoachOps.ValidationError.unknownRoutine("r1")) {
            _ = try CoachOps.preview(ops: [op], snapshot: snap, root: root, today: today, catalog: .builtIn)
        }
    }
}
