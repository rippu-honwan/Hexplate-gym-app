import copy
import datetime as dt
import io
import json
import urllib.error
import urllib.request
from pathlib import Path

import anyio
import pytest
from fastapi.testclient import TestClient

from hexserver import coach_web, mcp_server, mcp_write, stats
from hexserver.ai import AIBadRequestError
from hexserver.app import create_app
from hexserver.store import Store

REPO_ROOT = Path(__file__).resolve().parents[2]
HISTORY_FIXTURE = REPO_ROOT / "app/HexplateCore/Tests/HexplateCoreTests/Fixtures/history-state.json"
ARCHIVE_FIXTURE = REPO_ROOT / "app/HexplateCore/Tests/HexplateCoreTests/Fixtures/archive-cases.json"


def _today_utc() -> str:
    return dt.datetime.now(dt.timezone.utc).date().isoformat()


def _make_client(tmp_path: Path, doc: dict | None = None):
    app = create_app(tmp_path)
    client = TestClient(app)
    token = app.state.store.redeem(app.state.store.new_pair_code())
    assert token is not None
    if doc is not None:
        app.state.store.put(doc)
    headers = {"Authorization": f"Bearer {token}"}
    return app, client, headers


def _base_doc() -> dict:
    doc = json.loads(HISTORY_FIXTURE.read_text())
    doc["unit"] = "kg"
    doc["routineFolders"] = [{"id": "f1", "name": "Hypertrophy"}]
    return doc


# MARK: - Shared Archive Parity Fixture (Swift <-> Python)

def test_archive_parity_fixture():
    data = json.loads(ARCHIVE_FIXTURE.read_text())
    assert len(data["cases"]) >= 6
    for case in data["cases"]:
        state = copy.deepcopy(case["input"])
        ok = mcp_write.set_routine_archived(
            state,
            case["routineId"],
            case["archived"],
            case["today"],
        )
        assert ok is case["expectedOk"], f"case {case['name']} ok mismatch"
        assert state == case["expected"], f"case {case['name']} state mismatch"


# MARK: - HTTP Auth, Date Validation & Mandatory Two-Phase Commit

def test_http_auth_and_today_validation(tmp_path):
    _, client, headers = _make_client(tmp_path, _base_doc())
    today = _today_utc()

    # Unauthenticated -> 401
    r = client.post("/api/mcp/write", json={
        "action": "create_routine",
        "params": {"name": "Test", "exercises": [{"exercise_id": "0025", "sets": 3, "reps": 8}]},
        "today": today,
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r.status_code == 401

    # Missing / skewed today -> 400
    r = client.post("/api/mcp/write", headers=headers, json={
        "action": "create_routine",
        "params": {"name": "Test", "exercises": [{"exercise_id": "0025", "sets": 3, "reps": 8}]},
        "today": "2020-01-01",
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r.status_code == 400
    assert r.json()["code"] == "invalid-today"


def test_two_phase_commit_and_conflict(tmp_path):
    app, client, headers = _make_client(tmp_path, _base_doc())
    today = _today_utc()
    rev_before, _ = app.state.store.current()

    payload = {
        "action": "create_routine",
        "params": {
            "name": "Upper Power",
            "folder_id": "f1",
            "exercises": [{"exercise_id": "0025", "sets": 4, "reps": 6, "weight": 80}],
        },
        "today": today,
        "timezone": "UTC",
    }

    # dry_run=False without base_rev / base_wid -> 400
    r_missing = client.post("/api/mcp/write", headers=headers, json={**payload, "dry_run": False})
    assert r_missing.status_code == 400
    assert r_missing.json()["code"] == "missing_base"

    # Phase 1: dry_run=True
    r_dry = client.post("/api/mcp/write", headers=headers, json={**payload, "dry_run": True})
    assert r_dry.status_code == 200
    body_dry = r_dry.json()
    assert body_dry["ok"] is True and body_dry["dry_run"] is True
    assert body_dry["base_rev"] == rev_before
    assert isinstance(body_dry["base_wid"], str) and body_dry["base_wid"]
    assert app.state.store.current()[0] == rev_before

    # Stale base_rev -> 409
    r_stale = client.post("/api/mcp/write", headers=headers, json={
        **payload,
        "dry_run": False,
        "base_rev": body_dry["base_rev"] + 99,
        "base_wid": body_dry["base_wid"],
    })
    assert r_stale.status_code == 409
    assert r_stale.json()["rev"] == rev_before
    assert r_stale.json()["wid"] == body_dry["base_wid"]

    # Phase 2: commit with matching base_rev + base_wid -> 200
    r_commit = client.post("/api/mcp/write", headers=headers, json={
        **payload,
        "dry_run": False,
        "base_rev": body_dry["base_rev"],
        "base_wid": body_dry["base_wid"],
    })
    assert r_commit.status_code == 200
    body_commit = r_commit.json()
    assert body_commit["dry_run"] is False
    assert body_commit["rev"] == rev_before + 1

    _, saved = app.state.store.current()
    created = next(r for r in saved["routines"] if r["name"] == "Upper Power")
    assert created["folderId"] == "f1"
    assert created["_ts"] == saved["_ts"]


# MARK: - update_routine & Archive Guard

def test_update_routine_and_running_programme_guard(tmp_path):
    doc = _base_doc()
    rid = doc["routines"][0]["id"]
    today = _today_utc()
    doc["programmes"] = {
        "p1": {"id": "p1", "name": "Block", "at": 1700000000000, "weeks": [{}, {}], "days": {"1": [rid]}},
    }
    doc["programme"] = {"id": "p1", "startedOn": today, "cycle": 1, "bump": 0}
    app, client, headers = _make_client(tmp_path, doc)

    # Archiving a routine used by a running programme -> 409
    r_block = client.post("/api/mcp/write", headers=headers, json={
        "action": "update_routine",
        "params": {"routine_id": rid, "archived": True},
        "today": today,
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r_block.status_code == 409
    assert r_block.json()["code"] == "routine_in_programme"

    # End programme, then rename + move folder + archive
    rev, cur = app.state.store.current()
    cur["programme"] = None
    app.state.store.put(cur, base_rev=rev, base_wid=cur["_wid"])

    r_dry = client.post("/api/mcp/write", headers=headers, json={
        "action": "update_routine",
        "params": {"routine_id": rid, "name": "Old Push", "folder_id": "f1", "archived": True},
        "today": today,
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r_dry.status_code == 200
    b = r_dry.json()
    r_commit = client.post("/api/mcp/write", headers=headers, json={
        "action": "update_routine",
        "params": {"routine_id": rid, "name": "Old Push", "folder_id": "f1", "archived": True},
        "today": today,
        "timezone": "UTC",
        "dry_run": False,
        "base_rev": b["base_rev"],
        "base_wid": b["base_wid"],
    })
    assert r_commit.status_code == 200
    _, saved = app.state.store.current()
    updated = next(r for r in saved["routines"] if r["id"] == rid)
    assert updated["name"] == "Old Push"
    assert updated["folderId"] == "f1"
    assert updated["archived"] is True


# MARK: - log_workout Unit Conversion, Stamping & v1 Scope Guards

def _write_exercises(tmp_path, old_slots: list[dict], exercises: list[dict]) -> list[dict]:
    """Saves a routine with `old_slots`, replaces its exercises through the API, returns the stored slots."""
    doc = _base_doc()
    doc["routines"].append({"id": "r-slots", "name": "Slots", "ex": old_slots})
    app, client, headers = _make_client(tmp_path, doc)
    payload = {
        "action": "update_routine",
        "params": {"routine_id": "r-slots", "exercises": exercises},
        "today": _today_utc(),
        "timezone": "UTC",
    }
    preview = client.post("/api/mcp/write", headers=headers, json={**payload, "dry_run": True})
    assert preview.status_code == 200, preview.text
    base = {k: preview.json()[k] for k in ("base_rev", "base_wid")}
    saved = client.post("/api/mcp/write", headers=headers, json={**payload, "dry_run": False, **base})
    assert saved.status_code == 200, saved.text
    _, state = app.state.store.current()
    return next(r for r in state["routines"] if r["id"] == "r-slots")["ex"]


def test_update_routine_keeps_per_side_and_slot_settings(tmp_path):
    old = {"id": "1350", "sets": 3, "reps": 16, "repsMax": 20, "weight": 47.5, "side": True, "inc": 2.5}
    [slot] = _write_exercises(tmp_path, [old], [{"exercise_id": "1350", "sets": 2, "reps": 24, "weight": 42.5}])
    # The rep target is replaced as a whole, so the old repsMax goes; settings the caller did not mention stay.
    assert slot == {"id": "1350", "sets": 2, "reps": 24, "weight": 42.5, "side": True, "inc": 2.5}


def test_update_routine_sets_and_clears_per_side(tmp_path):
    old = [{"id": "1350", "sets": 3, "reps": 16, "side": True}, {"id": "1454", "sets": 3, "reps": 10}]
    row, press = _write_exercises(tmp_path, old, [
        {"exercise_id": "1350", "sets": 3, "reps": 10, "side": False},
        {"exercise_id": "1454", "sets": 3, "reps": 20, "side": True},
    ])
    assert "side" not in row
    assert press["side"] is True


def test_update_routine_matches_repeated_exercises_in_order(tmp_path):
    old = [{"id": "1350", "sets": 3, "reps": 16, "side": True}, {"id": "1350", "sets": 2, "reps": 10}]
    first, second = _write_exercises(tmp_path, old, [
        {"exercise_id": "1350", "sets": 3, "reps": 16},
        {"exercise_id": "1350", "sets": 2, "reps": 10},
    ])
    assert first["side"] is True
    assert "side" not in second


def test_update_routine_keeps_superset_only_while_partners_are_adjacent(tmp_path):
    pair = [
        {"id": "0165", "sets": 2, "reps": 12, "sg": "b", "sgRest": 60},
        {"id": "0194", "sets": 2, "reps": 12, "sg": "b", "sgRest": 60},
    ]
    curl, triceps = ({"exercise_id": i, "sets": 3, "reps": 12} for i in ("0165", "0194"))
    kept = _write_exercises(tmp_path / "kept", pair, [curl, triceps])
    assert [(e["sg"], e["sgRest"]) for e in kept] == [("b", 60), ("b", 60)]

    alone = _write_exercises(tmp_path / "alone", pair, [curl, {"exercise_id": "1350", "sets": 3, "reps": 10}])
    assert all("sg" not in e and "sgRest" not in e for e in alone)


def test_side_must_be_boolean(tmp_path):
    _, client, headers = _make_client(tmp_path, _base_doc())
    r = client.post("/api/mcp/write", headers=headers, json={
        "action": "create_routine",
        "params": {"name": "Bad side", "exercises": [{"exercise_id": "1350", "sets": 3, "reps": 20, "side": "yes"}]},
        "today": _today_utc(),
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r.status_code == 400
    assert "side" in r.json()["error"]


def test_get_routines_shows_per_side_and_superset(tmp_path):
    doc = _base_doc()
    doc["routines"] = [{"id": "r1", "name": "Pull", "ex": [
        {"id": "1350", "sets": 3, "reps": 20, "side": True},
        {"id": "0165", "sets": 2, "reps": 12, "sg": "b", "sgRest": 60},
    ]}]
    _make_client(tmp_path, doc)
    row, curl = mcp_server.routines(mcp_server.connect(tmp_path))["routines"][0]["exercises"]
    assert row["side"] is True
    assert (curl["sg"], curl["sgRest"]) == ("b", 60)


def test_log_workout_unit_conversion_stamping_and_guards(tmp_path):
    app, client, headers = _make_client(tmp_path, _base_doc())
    today = _today_utc()
    _, before_state = app.state.store.current()
    prev_highest = coach_web.highest_stamp(before_state)

    # Missing unit -> 400
    r_no_unit = client.post("/api/mcp/write", headers=headers, json={
        "action": "log_workout",
        "params": {
            "date": today,
            "entries": [{"exercise_id": "0025", "sets": [{"weight": 100, "reps": 5}]}],
        },
        "today": today,
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r_no_unit.status_code == 400

    # Per-side / dbLoad='each' / assisted -> 400
    for bad_entry in [
        {"exercise_id": "0025", "side": True, "sets": [{"weight": 20, "reps": 10}]},
        {"exercise_id": "0025", "dbLoad": "each", "sets": [{"weight": 20, "reps": 10}]},
        {"exercise_id": "0025", "bodyweight": True, "sets": [{"weight": 20, "reps": 10}]},
        {"exercise_id": "0025", "sets": [{"weight": 20, "reps": 10, "sides": {"L": {}, "R": {}}}]},
    ]:
        r_bad = client.post("/api/mcp/write", headers=headers, json={
            "action": "log_workout",
            "params": {"date": today, "unit": "kg", "entries": [bad_entry]},
            "today": today,
            "timezone": "UTC",
            "dry_run": True,
        })
        assert r_bad.status_code == 400

    # Assisted catalogue exercise -> 400
    assisted_id = next(
        ex_id for ex_id, ex in stats.exercise_index().items()
        if mcp_write._is_assisted_exercise(ex_id, before_state)
    )
    r_assisted = client.post("/api/mcp/write", headers=headers, json={
        "action": "log_workout",
        "params": {
            "date": today,
            "unit": "kg",
            "entries": [{"exercise_id": assisted_id, "sets": [{"weight": 30, "reps": 8}]}],
        },
        "today": today,
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r_assisted.status_code == 400

    # Happy path: lb input converted to profile global kg with exact 4-decimal factor
    params = {
        "date": today,
        "unit": "lb",
        "name": "Heavy Bench",
        "duration_min": 50,
        "bodyweight": 176.37,
        "entries": [
            {
                "exercise_id": "0025",
                "sets": [
                    {"weight": 135, "reps": 5, "warmup": True},
                    {"weight": 225, "reps": 5, "rir": 2},
                    {"weight": 225, "reps": 5, "done": True},
                ],
            }
        ],
    }
    r_dry = client.post("/api/mcp/write", headers=headers, json={
        "action": "log_workout",
        "params": params,
        "today": today,
        "timezone": "UTC",
        "dry_run": True,
    })
    assert r_dry.status_code == 200
    b = r_dry.json()

    r_commit = client.post("/api/mcp/write", headers=headers, json={
        "action": "log_workout",
        "params": params,
        "today": today,
        "timezone": "UTC",
        "dry_run": False,
        "base_rev": b["base_rev"],
        "base_wid": b["base_wid"],
    })
    assert r_commit.status_code == 200
    _, saved = app.state.store.current()
    w = saved["workouts"][-1]
    expected_w = round(225 * 0.45359237, 4)
    assert w["entries"][0]["sets"][1]["w"] == expected_w
    assert w["vol"] == round(expected_w * 5 * 2, 4)
    assert w["topW"] == expected_w
    assert w["_ts"] == saved["_ts"]
    assert w["_ts"] > prev_highest


# MARK: - update_schedule Rejects Archived Routines

def test_update_schedule_rejects_archived(tmp_path):
    doc = _base_doc()
    rid = doc["routines"][0]["id"]
    doc["routines"][0]["archived"] = True
    _, client, headers = _make_client(tmp_path, doc)
    today = _today_utc()

    for params in [
        {"week": {"1": [rid]}},
        {"day_plan": {today: rid}},
        {"rotation_sequence": [rid]},
    ]:
        r = client.post("/api/mcp/write", headers=headers, json={
            "action": "update_schedule",
            "params": params,
            "today": today,
            "timezone": "UTC",
            "dry_run": True,
        })
        assert r.status_code == 400


# MARK: - MCP Server Tool Gating, Annotations, Transport Hardening & Zero-SQLite Write Test

def test_mcp_write_gating_annotations_and_no_sqlite(tmp_path, monkeypatch):
    # Default: HEXPLATE_MCP_WRITE unset -> exactly 5 read-only tools
    monkeypatch.delenv("HEXPLATE_MCP_WRITE", raising=False)
    srv_ro = mcp_server.build(tmp_path)
    ro_tools = anyio.run(srv_ro.list_tools)
    assert {t.name for t in ro_tools} == {
        "get_summary", "get_exercise_history", "get_routines", "get_schema", "run_query",
    }

    # Enabled: HEXPLATE_MCP_WRITE=1 -> 9 tools, exact annotations, connect() NEVER called by writes
    monkeypatch.setenv("HEXPLATE_MCP_WRITE", "1")
    captured = []

    def fake_write_client(payload):
        captured.append(payload)
        return {"ok": True, "dry_run": payload["dry_run"], "base_rev": 1, "base_wid": "w1"}

    def forbid_connect(_folder):
        raise AssertionError("Write tools must never call mcp_server.connect()")

    monkeypatch.setattr(mcp_server, "connect", forbid_connect)
    srv_rw = mcp_server.build(tmp_path, write_client=fake_write_client)
    tools_by_name = {t.name: t for t in anyio.run(srv_rw.list_tools)}
    assert set(tools_by_name.keys()) == {
        "get_summary", "get_exercise_history", "get_routines", "get_schema", "run_query",
        "create_routine", "update_routine", "log_workout", "update_schedule",
    }
    assert tools_by_name["create_routine"].annotations.destructive_hint is False
    assert tools_by_name["log_workout"].annotations.destructive_hint is False
    assert tools_by_name["update_routine"].annotations.destructive_hint is True
    assert tools_by_name["update_schedule"].annotations.destructive_hint is True

    # Invoke each write tool via MCP server call_tool without local SQLite existing at all!
    today = _today_utc()
    anyio.run(srv_rw.call_tool, "create_routine", {
        "name": "Push",
        "exercises": [{"exercise_id": "0025", "sets": 3, "reps": 8}],
        "today": today,
        "timezone": "UTC",
    })
    anyio.run(srv_rw.call_tool, "update_routine", {
        "routine_id": "r1",
        "name": "Push v2",
        "today": today,
        "timezone": "UTC",
    })
    anyio.run(srv_rw.call_tool, "log_workout", {
        "date": today,
        "unit": "kg",
        "entries": [{"exercise_id": "0025", "sets": [{"weight": 80, "reps": 8}]}],
        "today": today,
        "timezone": "UTC",
    })
    anyio.run(srv_rw.call_tool, "update_schedule", {
        "week": {"1": ["r1"]},
        "today": today,
        "timezone": "UTC",
    })
    assert [c["action"] for c in captured] == [
        "create_routine", "update_routine", "log_workout", "update_schedule",
    ]
    assert all(c["dry_run"] is True and c["today"] == today and c["timezone"] == "UTC" for c in captured)


def test_validate_server_url_and_no_redirect(monkeypatch):
    # Allowed URLs
    assert mcp_server.validate_server_url("https://hex.example.com/") == "https://hex.example.com"
    assert mcp_server.validate_server_url("http://localhost:8765") == "http://localhost:8765"
    assert mcp_server.validate_server_url("http://127.0.0.1:8765") == "http://127.0.0.1:8765"
    assert mcp_server.validate_server_url("http://[::1]:8765") == "http://[::1]:8765"
    assert mcp_server.validate_server_url("http://100.64.10.2:8765") == "http://100.64.10.2:8765"
    assert mcp_server.validate_server_url("http://oci-vm.tail1234.ts.net:8765") == "http://oci-vm.tail1234.ts.net:8765"

    # Rejected URLs
    for bad in [
        "",
        "http://example.com:8765",
        "http://192.168.1.50:8765",
        "http://user:secret@localhost:8765",
        "https://example.com?foo=bar",
        "ftp://localhost:8765",
    ]:
        with pytest.raises(ValueError):
            mcp_server.validate_server_url(bad)

    # _NoRedirectHandler refuses 302 redirects
    handler = mcp_server._NoRedirectHandler()
    req = urllib.request.Request("https://example.com/api/mcp/write", method="POST")
    with pytest.raises(ValueError, match="redirect"):
        handler.redirect_request(req, None, 302, "Found", {}, "https://evil.example/steal")

    # post_mcp_write never leaks token on HTTP errors
    secret = "super-secret-bearer-token-12345"

    class FakeOpener:
        def open(self, req, timeout=15.0):
            raise urllib.error.HTTPError(
                req.full_url, 500, "Internal Error", {}, io.BytesIO(f"leaked {secret}".encode())
            )

    monkeypatch.setattr(urllib.request, "build_opener", lambda *a, **kw: FakeOpener())
    res = mcp_server.post_mcp_write({"action": "create_routine"}, server_url="http://localhost:8765", token=secret)
    assert "error" in res
    assert secret not in json.dumps(res)


# MARK: - Coach Web, Stats & MCP Read Archived Parity

def test_coach_web_stats_and_mcp_exclude_archived(tmp_path):
    doc = _base_doc()
    r0 = doc["routines"][0]
    r0["folderId"] = "f1"
    archived_id = "r-archived"
    doc["routines"].append({
        "id": archived_id,
        "name": "Retired Routine",
        "archived": True,
        "ex": [{"id": "0025", "sets": 3, "reps": 8}],
    })
    today = _today_utc()

    # stats.routines
    active_ids = [r["id"] for r in stats.routines(doc)]
    all_ids = [r["id"] for r in stats.routines(doc, include_archived=True)]
    assert archived_id not in active_ids
    assert archived_id in all_ids

    # coach_web snapshot excludes archived routines
    snap = coach_web._build_snapshot(doc, today, "UTC", "en", 1_765_000_000_000.0)
    alias_ids = [a["id"] for a in snap["routineAliases"]]
    assert r0["id"] in alias_ids
    assert archived_id not in alias_ids

    # coach_web preview_coach_ops rejects a routine archived after snapshot build
    stale_snap = copy.deepcopy(snap)
    stale_snap["routineAliases"].append({"alias": "R99", "id": archived_id, "name": "Retired Routine"})
    with pytest.raises(AIBadRequestError) as exc:
        coach_web.preview_coach_ops(
            doc,
            [{"type": "set_week_schedule", "days": [{"weekday": 1, "routineIds": [archived_id]}], "clearFutureOverrides": False}],
            snapshot=stale_snap,
            today=today,
        )
    assert exc.value.code == "unknown_routine"

    # mcp_server.routines excludes archived by default, includes folder_id
    store = Store(tmp_path)
    store.put(doc)
    store.db.close()
    db = mcp_server.connect(tmp_path)
    default_r = mcp_server.routines(db)["routines"]
    assert all(r["id"] != archived_id for r in default_r)
    r0_out = next(r for r in default_r if r["id"] == r0["id"])
    assert r0_out["folder_id"] == "f1"
    with_arch = mcp_server.routines(db, include_archived=True)["routines"]
    assert any(r["id"] == archived_id and r.get("archived") is True for r in with_arch)
