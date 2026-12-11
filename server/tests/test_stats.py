import json
from pathlib import Path

import pytest

from hexserver.stats import is_warmup, routines, weekly_muscle_sets

FIX = Path(__file__).resolve().parents[2] / "app/HexplateCore/Tests/HexplateCoreTests/Fixtures"
CASES = [(c, g) for c, g in zip(json.loads((FIX / "stats-cases.json").read_text()), json.loads((FIX / "stats-golden.json").read_text()))
         if c["op"] == "stats"]


@pytest.mark.parametrize("case,golden", CASES, ids=[c["name"] for c, _ in CASES])
def test_weekly_muscle_sets_match_golden(case, golden):
    """Same weekly sets per muscle as HexplateCore (stats-golden.json)."""
    got = [{k: m[k] for k in ("slug", "sets", "lo", "hi", "status")} for m in weekly_muscle_sets(case["state"], case["today"])]
    assert got == golden["result"]["muscles"]


def test_warmups_by_phase_or_flag():
    assert is_warmup({"phase": "warmup"}) and is_warmup({"warmup": True})
    assert not is_warmup({"phase": "work", "warmup": True}) and not is_warmup({"type": "warmup"})


def test_routines_filters_ai_clones_by_default():
    state = {
        "routines": [
            {"id": "push", "name": "Push", "ex": []},
            {"id": "ai-2026-11-25-p", "name": "Push", "ex": [], "aiClone": True, "cloneOf": "push"},
        ]
    }
    assert [r["id"] for r in routines(state)] == ["push"]
    assert [r["id"] for r in routines(state, include_clones=True)] == ["push", "ai-2026-11-25-p"]


def test_myorep_counts_as_one_effective_set():
    """A myorep row with mini-set clusters counts as 1 effective set (parity with Swift and restpause)."""
    state = {
        "unit": "kg",
        "workouts": [
            {
                "id": "w-myo",
                "d": "2026-12-11",
                "entries": [
                    {
                        "id": "0025",
                        "sets": [
                            {
                                "w": 60,
                                "r": 15,
                                "done": True,
                                "type": "myorep",
                                "clusters": [{"r": 5, "restSec": 15}, {"r": 5, "restSec": 15}, {"r": 4, "restSec": 15}],
                            }
                        ],
                    }
                ],
            }
        ],
    }
    muscles = {m["slug"]: m["sets"] for m in weekly_muscle_sets(state, "2026-12-11")}
    assert 0 < muscles["chest"] <= 1.0


def test_focus_priority_band_matches_target_of():
    """A Focus priority band written into muscleTargets ([12, 22]) is read back identically by stats.py."""
    state = {
        "unit": "kg",
        "muscleTargets": {"chest": [12, 22], "gluteal": [2, 4]},
        "musclePriority": {"chest": "focus", "gluteal": "maintain"},
        "workouts": [],
    }
    by_slug = {m["slug"]: m for m in weekly_muscle_sets(state, "2026-12-11")}
    assert (by_slug["chest"]["lo"], by_slug["chest"]["hi"]) == (12, 22)
    assert (by_slug["gluteal"]["lo"], by_slug["gluteal"]["hi"]) == (2, 4)
