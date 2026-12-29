"""Stage 1b server privacy & persistence tests: MCP restricted query connection,
PUT/GET byte-for-byte preservation of dailyHealth, and coach_web isolation."""
from __future__ import annotations

import datetime as dt
import json
import re
from pathlib import Path
from zoneinfo import ZoneInfo

from fastapi.testclient import TestClient

from hexserver import app as app_mod, coach_web, mcp_server
from hexserver.store import Store

FIXTURE = Path(__file__).resolve().parents[2] / "app/HexplateCore/Tests/HexplateCoreTests/Fixtures/history-state.json"


def _sample_daily_health() -> dict:
    return {
        "2026-12-16": {
            "sleepH": 7.42,
            "hrvMs": 54.5,
            "rhr": 52.0,
            "_f": {"sleepH": 1_734_500_000_000, "hrvMs": 1_734_500_000_000, "rhr": 1_734_500_000_000},
            "_by": {"sleepH": "iphone01", "hrvMs": "iphone01", "rhr": "iphone01"},
        },
        "2026-12-17": {
            "sleepH": 6.85,
            "hrvMs": 49.2,
            "_f": {"sleepH": 1_734_586_400_000, "hrvMs": 1_734_586_400_000},
            "_by": {"sleepH": "iphone01", "hrvMs": "iphone01"},
        },
    }


def _filled_db(tmp_path: Path) -> Path:
    doc = json.loads(FIXTURE.read_text())
    doc["dailyHealth"] = _sample_daily_health()
    store = Store(tmp_path)
    store.put(doc)
    # Seed a pairing code and token so secret-table denial tests hit non-empty tables.
    code = store.new_pair_code()
    store.redeem(code)
    store.new_pair_code()
    store.db.close()
    return tmp_path


def test_mcp_schema_omits_documents_body_and_secret_tables():
    assert "documents(rev, wid, ts, received_at)" in mcp_server.SCHEMA
    assert not re.search(r"\bbody\b", mcp_server.SCHEMA)
    assert "pair_codes" not in mcp_server.SCHEMA
    assert "tokens" not in mcp_server.SCHEMA
    assert "settings" not in mcp_server.SCHEMA


def test_mcp_query_denies_documents_body_and_secret_tables_while_tools_work(tmp_path):
    db = mcp_server.connect(_filled_db(tmp_path))
    try:
        denied_queries = [
            "SELECT body FROM documents",
            "SELECT * FROM documents",
            "SELECT json_extract(body, '$.dailyHealth') FROM documents",
            "WITH cte AS (SELECT body AS raw_doc FROM documents) SELECT raw_doc FROM cte",
            "SELECT (SELECT body FROM documents LIMIT 1) AS leaked",
            "SELECT code FROM pair_codes",
            "SELECT hash FROM tokens",
            "SELECT * FROM settings",
        ]
        for sql in denied_queries:
            res = mcp_server.query(db, sql)
            assert "error" in res, f"Expected authorization denial for: {sql}, got {res}"

        # Allowed queries continue working on the permanently restricted query connection.
        ex_res = mcp_server.query(db, "SELECT exname(exercise_id) FROM sets LIMIT 5")
        assert "error" not in ex_res
        assert ex_res["rows"] and all(isinstance(r[0], str) and r[0] for r in ex_res["rows"])

        cnt_res = mcp_server.query(db, "SELECT COUNT(*) FROM documents")
        assert "error" not in cnt_res
        assert cnt_res["rows"][0][0] == 1

        # Typed internal tools continue working through the internal connection.
        s = mcp_server.summary(db)
        assert s["workouts"] == 4
        r = mcp_server.routines(db)
        assert r["routines"]
        name = ex_res["rows"][0][0]
        h = mcp_server.exercise_history(db, name)
        assert h["exercise"] == name
    finally:
        db.close()


def test_server_put_get_preserves_daily_health_byte_for_byte(tmp_path):
    app = app_mod.create_app(tmp_path)
    code = app.state.store.new_pair_code()
    token = app.state.store.redeem(code)
    headers = {"Authorization": f"Bearer {token}"}
    client = TestClient(app)

    dh = _sample_daily_health()
    state = {"_ts": 1_734_590_000_000, "unit": "kg", "workouts": [], "dailyHealth": dh}
    put_res = client.put("/api/data", json={"state": state}, headers=headers)
    assert put_res.status_code == 200

    get_res = client.get("/api/data", headers=headers)
    assert get_res.status_code == 200
    returned_dh = get_res.json()["state"]["dailyHealth"]
    assert json.dumps(returned_dh, sort_keys=True) == json.dumps(dh, sort_keys=True)


def test_coach_web_never_leaks_daily_health_and_own_merge_excludes_it():
    # The coach only accepts the server's own date (`check_today`), so a fixed one goes stale.
    today = dt.datetime.now(ZoneInfo("Asia/Tokyo")).date()
    state = json.loads(FIXTURE.read_text())
    state["dailyHealth"] = {
        (today - dt.timedelta(days=1)).isoformat(): {
            "sleepH": 7.77,
            "hrvMs": 63.4,
            "rhr": 49.2,
            "_f": {"sleepH": 1_734_586_400_000},
            "_by": {"sleepH": "secret-dev-sentinel"},
        }
    }

    ctx = coach_web.build_web_coach_context(state, today=today.isoformat(), timezone="Asia/Tokyo", lang="en")
    serialized = json.dumps(ctx, sort_keys=True)
    assert "dailyHealth" not in serialized
    assert "secret-dev-sentinel" not in serialized
    assert "7.77" not in serialized
    assert "63.4" not in serialized

    # stamp_change never records dailyHealth in `edited`
    prev = {"_ts": 1000, "unit": "kg", "workouts": []}
    nxt = {"_ts": 1000, "unit": "kg", "workouts": [], "dailyHealth": _sample_daily_health()}
    coach_web.stamp_change(prev, nxt, wall_ms=2000)
    assert "dailyHealth" not in (nxt.get("edited") or {})
