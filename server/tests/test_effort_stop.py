"""Stage 1a server tests: stop tag passthrough, mcp_write validation, coach_web parity, schema docs."""
from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from hexserver import app as app_mod, coach_web, mcp_server, mcp_write, webhooks


def _sample_state():
    return {
        "_ts": 1_700_000_000_000,
        "unit": "kg",
        "workouts": [
            {
                "id": "w1",
                "d": "2026-12-18",
                "start": 1_700_000_000_000,
                "name": "Push",
                "entries": [
                    {
                        "id": "0025",
                        "sets": [
                            {"w": 100, "r": 8, "done": True, "stop": "pain"},
                            {"w": 80, "r": 8, "done": True, "stop": "slowed"},
                            {"w": 80, "r": 6, "done": True, "stop": "limit", "failure": True},
                        ],
                    }
                ],
            }
        ],
    }


def test_mcp_schema_documents_json_extract_stop():
    assert "json_extract(raw, '$.stop')" in mcp_server.SCHEMA


def test_webhooks_passes_stop_and_omits_on_warmup():
    out = webhooks._set_out({"w": 80, "r": 8, "done": True, "stop": "slowed"})
    assert out["stop"] == "slowed"
    warm = webhooks._set_out({"w": 40, "r": 10, "done": True, "warmup": True, "stop": "slowed"})
    assert "stop" not in warm
    sides = webhooks._set_out({
        "done": True,
        "stop": "limit",
        "sides": {
            "L": {"w": 20, "r": 8, "done": True},
            "R": {"w": 20, "r": 8, "done": True},
        },
    })
    assert sides["stop"] == "limit"


def test_coach_web_stop_and_pain_parity():
    state = _sample_state()
    w = state["workouts"][0]
    opts = coach_web._Opts("kg", 75.0)
    # Pain (100x8 -> 126.7) is excluded from session bests; slowed (80 x (8 + 1.5), rounded to 10 -> 106.7)
    # beats limit (80 x 6 -> 96.0), matching JS Stats.estimate1RM rounding.
    bests = coach_web._session_bests(w, opts)
    assert bests["0025"] == 106.7
    # Pain keeps its mechanical fatigue dose in session effective sets
    eff = coach_web._session_eff_sets(w, {}, opts)
    assert eff.get("chest", 0.0) > 2.5


def test_analytics_api_and_dashboard_csv_pass_stop(tmp_path):
    app = app_mod.create_app(tmp_path)
    app.state.store.put(_sample_state())
    client = TestClient(app)

    res = client.get("/analytics/api/workouts/w1")
    assert res.status_code == 200
    sets = res.json()["entries"][0]["sets"]
    assert [s["stop"] for s in sets] == ["pain", "slowed", "limit"]

    csv_res = client.get("/data/sets.csv")
    assert csv_res.status_code == 200
    lines = csv_res.text.strip().splitlines()
    assert lines[0].endswith(",stop")
    assert lines[1].endswith(",pain")
    assert lines[2].endswith(",slowed")
    assert lines[3].endswith(",limit")


def test_mcp_write_validates_stop_and_syncs_limit_failure():
    state = {"_ts": 1000, "unit": "kg", "workouts": []}
    ok_payload = {
        "unit": "kg",
        "date": "2026-12-18",
        "name": "Test",
        "entries": [
            {
                "exercise_id": "0025",
                "sets": [
                    {"weight": 80, "reps": 8, "stop": "slowed"},
                    {"weight": 80, "reps": 6, "stop": "limit"},
                ],
            }
        ],
    }
    mcp_write._apply_log_workout(state, ok_payload)
    sets = state["workouts"][-1]["entries"][0]["sets"]
    assert sets[0]["stop"] == "slowed"
    assert "failure" not in sets[0]
    assert sets[1]["stop"] == "limit"
    assert sets[1]["failure"] is True

    bad_payload = {
        "unit": "kg",
        "date": "2026-12-18",
        "name": "Bad",
        "entries": [
            {
                "exercise_id": "0025",
                "sets": [{"weight": 80, "reps": 8, "stop": "invalid_tag"}],
            }
        ],
    }
    with pytest.raises(mcp_write.MCPWriteError):
        mcp_write._apply_log_workout(state, bad_payload)
