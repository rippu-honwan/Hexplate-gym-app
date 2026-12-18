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
