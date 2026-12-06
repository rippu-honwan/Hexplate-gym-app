"""shared/stamp_parity_cases.json: one change and how the JavaScript stamps it. HexplateCore's
StampParityTests reads the same file. Written by app/scripts/merge-cases.mjs."""
import copy
import json
from pathlib import Path

from hexserver import coach_web as cw

CASES = Path(__file__).resolve().parents[2] / "shared/stamp_parity_cases.json"


def test_matches_the_shared_cases():
    cases = json.loads(CASES.read_text())
    assert len(cases) >= 300
    wrong = []
    for c in cases:
        nxt = copy.deepcopy(c["next"])
        nxt["_ts"] = cw.stamp_change(c["prev"], nxt, c["wall"])
        if nxt != c["expected"]:
            wrong.append(c["name"])
    assert wrong == []
