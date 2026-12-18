"""Tests for Stage 2 fatigueModel dataset exposure and `/analytics/api/fatigue-research` telemetry."""
from __future__ import annotations

import datetime as dt
from typing import Any

from fastapi.testclient import TestClient

from hexserver import app as app_mod


def test_analytics_dataset_exposes_only_numeric_and_boolean_fatigue_model_fields(tmp_path):
    app = app_mod.create_app(tmp_path)
    app.state.store.put({
        "_ts": 1_734_500_000_000,
        "unit": "kg",
        "workouts": [],
        "fatigueModel": {
            "v": 2,
            "fingerprint": "abcdef1234567890",
            "tauF": 150.0,
            "beta": 0.025,
            "k": 0.015,
            "hFit": 36.0,
            "deltaSlow": 1.5,
            "cleanSessions": 12,
            "hCalibrating": True,
            "noMeasurableMultiDay": False,
            "tauFFixed": True,
            "validated": False,
            "nEval": 18,
            "nEvalSessions": 6,
            "maeM1": 0.72,
            "maeM0b": 0.81,
            "tRefDay": 20500.0,
            "slopeG": 0.001,
            "baselines": {"0025": 4.6052},
            "updatedAt": 1_734_500_000_000,
        },
    })
    client = TestClient(app)
    res = client.get("/analytics/api/dataset")
    assert res.status_code == 200
    fm = res.json()["fatigueModel"]
    assert fm["v"] == 2
    assert fm["tauF"] == 150.0
    assert fm["cleanSessions"] == 12
    assert fm["hCalibrating"] is True
    assert fm["validated"] is False
    assert fm["nEvalSessions"] == 6
    assert fm["baselineCount"] == 1
    # Raw strings and per-exercise baselines are never leaked in the overview payload.
    assert "fingerprint" not in fm
    assert "baselines" not in fm
    assert "tRefDay" not in fm
    assert "slopeG" not in fm


def test_fatigue_research_empty_state(tmp_path):
    app = app_mod.create_app(tmp_path)
    app.state.store.put({"unit": "kg", "workouts": []})
    client = TestClient(app)
    res = client.get("/analytics/api/fatigue-research")
    assert res.status_code == 200
    assert res.headers.get("cache-control") == "no-store"
    body = res.json()
    assert body["model"] is None
    raw = body["rawCapture"]
    assert raw["totalWorkouts"] == 0
    assert raw["totalWorkSets"] == 0
    assert raw["rawTaggedSessions"] == 0
    assert raw["rest"]["totalPairs"] == 0
    assert raw["rest"]["medianSec"] is None
    assert raw["rest"]["iqrSec"] is None
    assert raw["formulaCReadiness"] == {
        "dailyHealthDaysCount": 0,
        "pairedHealthSessions": 0,
        "pairedNutritionSessions": 0,
        "targetPairedSessions": 30,
    }


def test_fatigue_research_stop_classifier_side_aware_and_workout_detail_parity(tmp_path):
    app = app_mod.create_app(tmp_path)
    app.state.store.put({
        "unit": "kg",
        "workouts": [
            {
                "id": "w-side",
                "d": "2026-10-10",
                "name": "Unilateral Push",
                "entries": [
                    {
                        "id": "0025",
                        "sets": [
                            # Warmup must be ignored even if tagged.
                            {"w": 20, "r": 10, "done": True, "phase": "warmup", "stop": "limit"},
                            # Incomplete working set must be ignored.
                            {"w": 60, "r": 8, "done": False, "stop": "easy"},
                            # Per-side set: L slowed, R limit -> counted ONCE as one `limit`
                            # and velocity loss counted ONCE as mean (0.10, 0.20) = 15.0%.
                            {
                                "sides": {
                                    "L": {"w": 20, "r": 10, "done": True, "stop": "slowed", "vel": {"loss": 0.10}},
                                    "R": {"w": 20, "r": 9, "done": True, "stop": "limit", "vel": {"loss": 0.20}},
                                }
                            },
                            # Legacy failure boolean without stop maps to `limit`.
                            {"w": 80, "r": 6, "done": True, "failure": True},
                            # Legacy numeric RIR maps to `legacyRir`.
                            {"w": 80, "r": 8, "done": True, "rir": 2},
                            # No stop / failure / RIR maps to `untagged`.
                            {"w": 80, "r": 8, "done": True},
                        ],
                    }
                ],
            }
        ],
    })
    client = TestClient(app)

    res = client.get("/analytics/api/fatigue-research")
    assert res.status_code == 200
    raw = res.json()["rawCapture"]
    assert raw["totalWorkouts"] == 1
    assert raw["totalWorkSets"] == 4
    assert raw["rawTaggedSessions"] == 1
    assert raw["effortCounts"] == {
        "easy": 0,
        "slowed": 0,
        "limit": 2,
        "pain": 0,
        "legacyRir": 1,
        "untagged": 1,
    }
    vel_map = {row["tag"]: row for row in raw["velocityByTag"]}
    assert vel_map["limit"] == {"tag": "limit", "n": 1, "meanLossPct": 15.0, "medianLossPct": 15.0}
    assert vel_map["slowed"]["n"] == 0
    assert vel_map["easy"]["n"] == 0

    # C2: Verify workout detail still surfaces per-side stop tags identically for canonical lowercase input.
    detail = client.get("/analytics/api/workouts/w-side")
    assert detail.status_code == 200
    rows = detail.json()["entries"][0]["sets"]
    side_rows = [r for r in rows if r["side"] in ("L", "R")]
    assert [(r["side"], r["stop"]) for r in side_rows] == [("L", "slowed"), ("R", "limit")]


def test_fatigue_research_rest_and_rep_drop_pinned_to_swift(tmp_path):
    app = app_mod.create_app(tmp_path)
    t0_ms = int(dt.datetime(2026, 10, 12, 10, 0, 0, tzinfo=dt.timezone.utc).timestamp() * 1000)
    app.state.store.put({
        "unit": "kg",
        "workouts": [
            {
                "id": "w-rest",
                "d": "2026-10-12",
                "name": "Bench Session",
                "entries": [
                    {
                        "id": "0025",
                        "sets": [
                            # S1 finished at t0
                            {"w": 80, "r": 10, "done": True, "stop": "slowed", "at": t0_ms},
                            # S2 started 90 s after S1 -> timedStarted = 90.0 s (bucket 90-150s), delta = -2 -> shortRest
                            {
                                "w": 80,
                                "r": 8,
                                "done": True,
                                "stop": "limit",
                                "startedAt": t0_ms + 90_000,
                                "at": t0_ms + 120_000,
                            },
                            # S3 no startedAt; at is 210 s after S2.at, r = 10 -> est rest = 210 - 3*10 = 180.0 s (150-240s)
                            # delta = +2 -> longRest
                            {
                                "w": 80,
                                "r": 10,
                                "done": True,
                                "stop": "slowed",
                                "at": t0_ms + 330_000,
                            },
                            # S4 started 1900 s (> 1800 s maxRestSec) after S3.at -> untimed
                            {
                                "w": 80,
                                "r": 9,
                                "done": True,
                                "stop": "slowed",
                                "startedAt": t0_ms + 2_230_000,
                                "at": t0_ms + 2_260_000,
                            },
                            # S5 started 60 s after S4.at (<90s) -> timedStarted, but `pain` excluded from repDropByRest!
                            {
                                "w": 80,
                                "r": 4,
                                "done": True,
                                "stop": "pain",
                                "startedAt": t0_ms + 2_320_000,
                                "at": t0_ms + 2_335_000,
                            },
                        ],
                    },
                    {
                        "id": "0027",
                        "sets": [
                            # Different entry only 30 s after Entry 1's last set -> MUST NOT be paired across entries.
                            {
                                "w": 60,
                                "r": 10,
                                "done": True,
                                "stop": "easy",
                                "startedAt": t0_ms + 2_365_000,
                                "at": t0_ms + 2_395_000,
                            }
                        ],
                    },
                ],
            }
        ],
    })
    client = TestClient(app)
    res = client.get("/analytics/api/fatigue-research")
    assert res.status_code == 200
    rest = res.json()["rawCapture"]["rest"]

    assert rest["totalPairs"] == 4
    assert rest["timedStartedPairs"] == 2
    assert rest["timedEstimatedPairs"] == 1
    assert rest["untimedPairs"] == 1
    assert rest["timedPct"] == 75.0
    # Timed rests are [60.0, 90.0, 180.0]: median = 90.0, Q1 = 75.0, Q3 = 135.0, IQR = 60.0
    assert rest["medianSec"] == 90.0
    assert rest["iqrSec"] == 60.0
    buckets = {b["key"]: b["count"] for b in rest["buckets"]}
    assert buckets == {"<90s": 1, "90-150s": 1, "150-240s": 1, ">240s": 0}
    # S5 (pain) must be excluded from shortRest rep-drop average.
    assert rest["repDropByRest"]["shortRest"] == {"n": 1, "meanDeltaReps": -2.0}
    assert rest["repDropByRest"]["longRest"] == {"n": 1, "meanDeltaReps": 2.0}


def test_fatigue_research_privacy_non_leakage_and_wake_date_pairing(tmp_path):
    """C3: Seed real sensitive health/nutrition/model fields and recursively prove zero leakage."""
    app = app_mod.create_app(tmp_path)
    app.state.store.put({
        "unit": "kg",
        "dailyHealth": {
            "2026-10-01": {"hrv": 64.5, "rhr": 51.0, "sleep": 444, "sleepHours": 7.4},
            "2026-10-02": {"hrv": 58.2, "rhr": 54.0, "sleep": 410, "sleepHours": 6.8},
            "2026-10-03": {"hrv": 70.1, "rhr": 49.0, "sleep": 480, "sleepHours": 8.0},
        },
        "meals": {
            "m1": {"id": "m1", "date": "2026-10-02", "name": "Rice Bowl", "kcal": 720, "protein": 58, "carbs": 75, "fat": 18},
            "m_del": {"id": "m_del", "date": "2026-10-03", "deleted": True, "kcal": 500, "protein": 40},
        },
        "fatigueModel": {
            "v": 2,
            "fingerprint": "secret-fingerprint-hash-999",
            "tauF": 140.0,
            "beta": 0.028,
            "k": 0.017,
            "hFit": 42.0,
            "deltaSlow": 1.6,
            "cleanSessions": 24,
            "hCalibrating": False,
            "noMeasurableMultiDay": False,
            "tauFFixed": False,
            "validated": True,
            "nEval": 34,
            "nEvalSessions": 12,
            "maeM1": 0.61,
            "maeM0b": 0.78,
            "baselines": {"0025": 4.6052, "0027": 4.1897},
            "updatedAt": 1_760_000_000_000,
        },
        "workouts": [
            {
                "id": "w1",
                "d": "2026-10-02",
                "name": "Upper A",
                "entries": [
                    {"id": "0025", "sets": [{"w": 80, "r": 8, "done": True, "stop": "slowed"}]}
                ],
            },
            {
                "id": "w2",
                "d": "2026-10-03",
                "name": "Recovery Mobility",
                "entries": [
                    {"id": "0025", "sets": [{"w": 40, "r": 10, "done": True, "stop": "easy"}]}
                ],
            },
        ],
    })
    client = TestClient(app)
    res = client.get("/analytics/api/fatigue-research")
    assert res.status_code == 200
    body = res.json()

    # Model carries integer baselineCount only, never raw baselines or fingerprint.
    assert body["model"]["baselineCount"] == 2
    assert body["model"]["validated"] is True
    assert body["rawCapture"]["rawTaggedSessions"] == 1
    # Only w1 (2026-10-02) has slowed/limit sets and pairs with wake-date dailyHealth + non-deleted meal.
    assert body["rawCapture"]["formulaCReadiness"] == {
        "dailyHealthDaysCount": 3,
        "pairedHealthSessions": 1,
        "pairedNutritionSessions": 1,
        "targetPairedSessions": 30,
    }

    forbidden = ("hrv", "rhr", "sleep", "kcal", "protein", "fingerprint", "baselines")

    def walk(node: Any, path: str = "") -> None:
        if isinstance(node, dict):
            for k, v in node.items():
                kl = str(k).lower()
                for token in forbidden:
                    assert token not in kl, f"Forbidden key substring {token!r} at {path}.{k}"
                # Exempt user-entered workout name text under recentSessions[].name.
                next_path = f"{path}.{k}" if path else str(k)
                if next_path.endswith(".name") and "recentSessions" in path:
                    continue
                walk(v, next_path)
        elif isinstance(node, list):
            for idx, item in enumerate(node):
                walk(item, f"{path}[{idx}]")
        elif isinstance(node, str):
            vl = node.lower()
            for token in forbidden:
                assert token not in vl, f"Forbidden value substring {token!r} at {path}: {node!r}"
            # Prove dailyHealth-only date keys are never exposed as a date list.
            assert "2026-10-01" not in node, f"Leaked dailyHealth-only date at {path}: {node!r}"

    walk(body)
