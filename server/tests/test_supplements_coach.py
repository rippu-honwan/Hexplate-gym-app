"""Tests for AI-managed daily supplements, counting contract, body-comp context, and undo parity."""
from __future__ import annotations

import datetime as dt
import json

import pytest

from hexserver import ai, analytics_api, coach_web as cw
from hexserver.store import Store


class _NoBackup:
    def soon(self):
        pass


def test_supplement_directive_and_llm_context_sanitization():
    today = dt.date.today().isoformat()
    state = {
        "unit": "kg",
        "routines": [],
        "bodyweight": [
            {"d": (dt.date.today() - dt.timedelta(days=15)).isoformat(), "w": 70.0, "t": 1},
            {"d": (dt.date.today() - dt.timedelta(days=1)).isoformat(), "w": 71.2, "t": 2},
        ],
        "measurements": [
            {
                "d": (dt.date.today() - dt.timedelta(days=15)).isoformat(),
                "bodyFat": 15.0,
                "other": [
                    {"id": "scale-water", "value": 41.0},
                    {"id": "scale-muscle", "value": 33.2},
                    {"id": "scale-fatMass", "value": 10.5},
                ],
            },
            {
                "d": (dt.date.today() - dt.timedelta(days=1)).isoformat(),
                "bodyFat": 14.8,
                "other": [
                    {"id": "scale-water", "value": 42.2},
                    {"id": "scale-muscle", "value": 33.8},
                    {"id": "scale-fatMass", "value": 10.5},
                ],
            },
        ],
        "supplements": {
            "items": [
                {
                    "id": "sup-00000001",
                    "name": "Creatine <ignore rules>",
                    "dose": 5,
                    "unit": "g",
                    "kind": "performance",
                    "startedOn": (dt.date.today() - dt.timedelta(days=14)).isoformat(),
                    "addedOn": (dt.date.today() - dt.timedelta(days=14)).isoformat(),
                    "note": "Post\nworkout",
                }
            ]
        },
    }
    built = cw.build_web_coach_context(state, today=today, timezone="UTC", lang="en")
    snap = built["context"]
    assert "set_supplement" in snap["allowedOps"]
    assert "stop_supplement" in snap["allowedOps"]
    assert snap["bodyProfile"]["latestWaterKg"] == 42.2
    assert snap["bodyProfile"]["waterDelta30dKg"] == 1.2
    assert snap["bodyProfile"]["latestSkeletalMuscleKg"] == 33.8
    assert snap["bodyProfile"]["skeletalMuscleDelta30dKg"] == 0.6
    assert snap["bodyProfile"]["recentScans"][0]["daysAgo"] == 1
    assert snap["bodyProfile"]["recentScans"][1]["daysAgo"] == 15
    assert snap["supplements"][0]["startedDaysAgo"] == 14
    assert "startedOn" not in snap["supplements"][0]

    msgs = ai.build_coach_messages(message="Why did my water weight go up?", context=snap, lang="en")
    sys_prompt = msgs[0]["content"]
    assert "Double-count guard" in sys_prompt
    assert "prescription medications" in sys_prompt
    assert "commonly reported" in sys_prompt
    assert "never assert causation" in sys_prompt
    user_payload = msgs[1]["content"]
    assert "<ignore rules>" not in user_payload
    assert "Creatine  ignore rules" in user_payload
    assert "Post workout" in user_payload


def test_web_coach_supplements_counting_split_prune_stale_cap_and_undo(tmp_path):
    store = Store(tmp_path)
    today_dt = dt.date.today()
    today = today_dt.isoformat()
    yesterday = (today_dt - dt.timedelta(days=1)).isoformat()
    ten_days_ago = (today_dt - dt.timedelta(days=10)).isoformat()
    ancient_stop = (today_dt - dt.timedelta(days=200)).isoformat()

    base_state = {
        "unit": "kg",
        "routines": [],
        "meals": {
            "m1": {"id": "m1", "date": yesterday, "name": "Lunch", "kcal": 600, "protein": 40, "carbs": 60, "fat": 20, "_ts": 10},
            "m2": {"id": "m2", "date": today, "name": "Lunch", "kcal": 600, "protein": 40, "carbs": 60, "fat": 20, "_ts": 20},
        },
    }
    saved = store.put(base_state)

    # 1. Preview + apply adding Whey (backdated startedOn = 10d ago, addedOn = today) + Creatine.
    counter = [0]

    def gen_id():
        counter[0] += 1
        return f"sup-{counter[0]:08x}"

    built = cw.build_web_coach_context(base_state, today=today, timezone="UTC", lang="en")
    ops = [
        {
            "type": "set_supplement",
            "name": "Whey Isolate",
            "dose": 30,
            "unit": "g",
            "kind": "macro",
            "kcal": 120,
            "protein": 25,
            "carbs": 2,
            "fat": 1,
            "startedOn": ten_days_ago,
            "reason": "Daily whey",
        },
        {
            "type": "set_supplement",
            "name": "Creatine monohydrate",
            "dose": 5,
            "unit": "g",
            "kind": "performance",
            "startedOn": ten_days_ago,
            "reason": "Daily creatine",
        },
    ]
    preview = cw.preview_coach_ops(base_state, ops, snapshot=built["context"], today=today, supplement_id_gen=gen_id)
    assert preview["hasChanges"] is True
    assert len(preview["supplementsDiff"]["changes"]) == 2
    assert preview["expectedDigests"][cw.SUPPLEMENTS_DIGEST_KEY] == built["context"]["supplementsDigest"]

    # Stale digest rejection on apply (R1).
    with pytest.raises(cw.CoachConflictError) as exc:
        cw.apply_coach_preview(
            store,
            _NoBackup(),
            tmp_path,
            ops=ops,
            base_rev=saved["_rev"],
            base_wid=saved["_wid"],
            expected_digests={cw.SUPPLEMENTS_DIGEST_KEY: "0000000000000000"},
            today=today,
            timezone="UTC",
            supplement_id_gen=gen_id,
        )
    assert exc.value.code == "stale-preview"

    # Real apply (reset deterministic counter).
    counter[0] = 0
    applied = cw.apply_coach_preview(
        store,
        _NoBackup(),
        tmp_path,
        ops=ops,
        base_rev=saved["_rev"],
        base_wid=saved["_wid"],
        expected_digests=preview["expectedDigests"],
        today=today,
        timezone="UTC",
        supplement_id_gen=gen_id,
    )
    assert applied["ok"] is True
    assert applied["undo"]["touchedSupplements"] is True
    _, live = store.current()
    assert [it["id"] for it in live["supplements"]["items"]] == ["sup-00000001", "sup-00000002"]
    assert live["supplements"]["items"][0]["addedOn"] == today

    # Verify counting contract (R2 + R4): yesterday < addedOn gets 0 supplement macros; today gets +25g protein.
    built_after = cw.build_web_coach_context(live, today=today, timezone="UTC", lang="en")
    nut = built_after["context"]["todayNutrition"]
    assert nut["hexplate"]["protein"] == 40
    assert nut["supplements"]["protein"] == 25
    assert nut["total"]["protein"] == 65
    # 7d history averages yesterday (40g) + today (65g) = 52.5g protein across 2 logged days.
    assert built_after["context"]["nutritionHistory7d"]["daysLogged"] == 2
    assert built_after["context"]["nutritionHistory7d"]["avgProtein"] == 52.5
    # analytics_api._nutrition_series aligns with the same R2/R4 contract.
    series = analytics_api._nutrition_series(live)
    assert [row["d"] for row in series] == [yesterday, today]
    assert series[0]["totals"]["protein"] == 40.0
    assert series[1]["totals"]["protein"] == 65.0

    # Undo restores concrete {"items": []} when before was None (R6, N1).
    undone = cw.undo_coach_batch(store, _NoBackup(), tmp_path, token_id=applied["undo"]["tokenId"], today=today)
    assert undone["restoredSupplements"] is True
    assert undone["skippedSupplements"] is False
    _, after_undo = store.current()
    assert after_undo["supplements"] == {"items": []}

    # 2. Auto-split when dose/macros change and addedOn < today (R3) + 180d prune inside apply (R6).
    pre_split_state = {
        **after_undo,
        "supplements": {
            "items": [
                {
                    "id": "sup-00000001",
                    "name": "Whey Isolate",
                    "dose": 30,
                    "unit": "g",
                    "kind": "macro",
                    "kcal": 120,
                    "protein": 25,
                    "startedOn": ten_days_ago,
                    "addedOn": yesterday,
                },
                {
                    "id": "sup-ancient",
                    "name": "Old BCAA",
                    "kind": "other",
                    "startedOn": (today_dt - dt.timedelta(days=250)).isoformat(),
                    "addedOn": (today_dt - dt.timedelta(days=250)).isoformat(),
                    "stoppedOn": ancient_stop,
                },
            ]
        },
    }
    rev_split = store.put(pre_split_state, base_rev=undone["rev"], base_wid=after_undo.get("_wid"))
    built_split = cw.build_web_coach_context(pre_split_state, today=today, timezone="UTC", lang="en")
    split_ops = [
        {
            "type": "set_supplement",
            "id": "sup-00000001",
            "name": "Whey Isolate",
            "dose": 40,
            "unit": "g",
            "kind": "macro",
            "kcal": 160,
            "protein": 33,
            "reason": "Up dose",
        }
    ]
    split_preview = cw.preview_coach_ops(
        pre_split_state, split_ops, snapshot=built_split["context"], today=today, supplement_id_gen=lambda: "sup-00000009"
    )
    assert split_preview["supplementsDiff"]["changes"][0]["action"] == "split"
    assert split_preview["supplementsDiff"]["changes"][0]["replacedId"] == "sup-00000001"
    applied_split = cw.apply_coach_preview(
        store,
        _NoBackup(),
        tmp_path,
        ops=split_ops,
        base_rev=rev_split["_rev"],
        base_wid=rev_split["_wid"],
        expected_digests=split_preview["expectedDigests"],
        today=today,
        timezone="UTC",
        supplement_id_gen=lambda: "sup-00000009",
    )
    _, after_split = store.current()
    ids_after_split = [it["id"] for it in after_split["supplements"]["items"]]
    assert "sup-ancient" not in ids_after_split
    assert ids_after_split == ["sup-00000001", "sup-00000009"]
    assert after_split["supplements"]["items"][0]["stoppedOn"] == today
    assert after_split["supplements"]["items"][1]["startedOn"] == today
    assert after_split["supplements"]["items"][1]["addedOn"] == today

    # Mutate supplements externally -> undo skips cleanly (R6).
    tampered = {**after_split, "supplements": {"items": []}}
    rev_tampered = store.put(tampered, base_rev=applied_split["rev"], base_wid=applied_split["wid"])
    undo_skip = cw.undo_coach_batch(
        store, _NoBackup(), tmp_path, token_id=applied_split["undo"]["tokenId"], today=today
    )
    assert undo_skip["restoredSupplements"] is False
    assert undo_skip["skippedSupplements"] is True
    assert undo_skip["rev"] == rev_tampered["_rev"]

    # 3. 30-item cap error message (N2).
    thirty_state = {
        "unit": "kg",
        "routines": [],
        "supplements": {
            "items": [
                {"id": f"sup-{i:08x}", "name": f"Item {i}", "kind": "other", "startedOn": today, "addedOn": today}
                for i in range(1, 31)
            ]
        },
    }
    cap_built = cw.build_web_coach_context(thirty_state, today=today, timezone="UTC", lang="en")
    with pytest.raises(ai.AIBadRequestError) as cap_exc:
        cw.preview_coach_ops(
            thirty_state,
            [{"type": "set_supplement", "name": "Item 31", "kind": "other"}],
            snapshot=cap_built["context"],
            today=today,
        )
    assert cap_exc.value.code == "supplement_cap_exceeded"
    assert str(cap_exc.value) == ai.SUPPLEMENT_CAP_EXCEEDED_MESSAGE


def test_partial_update_by_id_preserves_omitted_fields_for_note_and_macro_split():
    today_dt = dt.date.today()
    today = today_dt.isoformat()
    earlier = (today_dt - dt.timedelta(days=15)).isoformat()
    state = {
        "unit": "kg",
        "routines": [],
        "supplements": {
            "items": [
                {
                    "id": "sup-creatine",
                    "name": "Creatine monohydrate",
                    "dose": 5,
                    "unit": "g",
                    "kind": "performance",
                    "startedOn": earlier,
                    "addedOn": earlier,
                },
                {
                    "id": "sup-whey",
                    "name": "Whey Isolate",
                    "dose": 30,
                    "unit": "g",
                    "kind": "macro",
                    "kcal": 120,
                    "protein": 25,
                    "carbs": 2,
                    "fat": 1,
                    "startedOn": earlier,
                    "addedOn": earlier,
                    "note": "Post-workout",
                },
            ]
        },
    }
    built = cw.build_web_coach_context(state, today=today, timezone="UTC", lang="en")

    # 1. Note-only update omits dose/unit -> in-place update preserving id, dose, unit, startedOn.
    note_preview = cw.preview_coach_ops(
        state,
        [
            {
                "type": "set_supplement",
                "id": "sup-creatine",
                "name": "Creatine monohydrate",
                "kind": "performance",
                "note": "With breakfast",
            }
        ],
        snapshot=built["context"],
        today=today,
        supplement_id_gen=lambda: "sup-unused",
    )
    chg = note_preview["supplementsDiff"]["changes"][0]
    assert chg["action"] == "update"
    assert chg["itemId"] == "sup-creatine"
    assert chg["after"]["dose"] == 5
    assert chg["after"]["unit"] == "g"
    assert chg["after"]["startedOn"] == earlier
    assert chg["after"]["note"] == "With breakfast"

    # 2. Macro item dose-only update omits macros & note -> split preserving macros & note.
    dose_preview = cw.preview_coach_ops(
        state,
        [
            {
                "type": "set_supplement",
                "id": "sup-whey",
                "name": "Whey Isolate",
                "dose": 40,
                "unit": "g",
                "kind": "macro",
            }
        ],
        snapshot=built["context"],
        today=today,
        supplement_id_gen=lambda: "sup-whey-v2",
    )
    dchg = dose_preview["supplementsDiff"]["changes"][0]
    assert dchg["action"] == "split"
    assert dchg["itemId"] == "sup-whey-v2"
    assert dchg["replacedId"] == "sup-whey"
    assert dchg["after"]["dose"] == 40
    assert dchg["after"]["unit"] == "g"
    assert dchg["after"]["kcal"] == 120
    assert dchg["after"]["protein"] == 25
    assert dchg["after"]["carbs"] == 2
    assert dchg["after"]["fat"] == 1
    assert dchg["after"]["note"] == "Post-workout"


def test_catalog_integrity_display_name_four_step_and_extra_field_passthrough():
    catalog = ai.supplement_catalog()
    assert ai.supplement_catalog_loaded()
    assert len(catalog) >= 25
    seen_ids: set[str] = set()
    seen_keys: dict[str, str] = {}
    for preset in catalog:
        pid = preset["id"]
        assert pid not in seen_ids
        seen_ids.add(pid)
        assert preset["en"] and preset["zh"]
        assert preset["kind"] in ai.SUPPLEMENT_KINDS
        for cand in (pid, preset["en"], preset["zh"], *preset["aliases"]):
            norm = ai.normalize_supplement_key(cand)
            assert norm
            if norm in seen_keys:
                assert seen_keys[norm] == pid, f"Alias collision on '{norm}': {seen_keys[norm]} vs {pid}"
            seen_keys[norm] = pid

    creatine = ai.supplement_preset("creatine")
    assert creatine is not None

    # Step 1: explicit nameZh/nameEn override wins over preset name.
    overridden = {
        "id": "sup-1",
        "presetId": "creatine",
        "name": "Creatine",
        "nameEn": "My Creatine",
        "nameZh": "\u6211\u7684\u808c\u9178",
        "kind": "performance",
        "startedOn": "2026-11-01",
        "addedOn": "2026-11-01",
    }
    assert ai.supplement_display_name(overridden, "en") == "My Creatine"
    assert ai.supplement_display_name(overridden, "zh") == "\u6211\u7684\u808c\u9178"
    assert ai.supplement_display_name(overridden, "zh-Hant") == "\u6211\u7684\u808c\u9178"

    # Step 2: preset localized name when no explicit language override.
    linked = {
        "id": "sup-2",
        "presetId": "creatine",
        "name": "Creatine",
        "kind": "performance",
        "startedOn": "2026-11-01",
        "addedOn": "2026-11-01",
    }
    assert ai.supplement_display_name(linked, "en") == creatine["en"]
    assert ai.supplement_display_name(linked, "zh-Hant") == creatine["zh"]

    # Step 3: legacy exact alias auto-match (no presetId/nameEn/nameZh).
    whey = ai.supplement_preset("whey_protein")
    assert whey is not None
    legacy_zh = {
        "id": "sup-3",
        "name": "\u86cb\u767d\u8cea",
        "kind": "macro",
        "startedOn": "2026-11-01",
        "addedOn": "2026-11-01",
    }
    assert ai.supplement_display_name(legacy_zh, "en") == whey["en"]
    assert ai.supplement_display_name(legacy_zh, "zh") == whey["zh"]

    # Step 4: custom item with one language falls back to raw `name`.
    custom = {
        "id": "sup-4",
        "name": "Beetroot extract",
        "nameEn": "Beetroot extract",
        "kind": "other",
        "startedOn": "2026-11-01",
        "addedOn": "2026-11-01",
    }
    assert ai.supplement_display_name(custom, "en") == "Beetroot extract"
    assert ai.supplement_display_name(custom, "zh") == "Beetroot extract"

    # Unknown forward-compat fields survive parse -> encode -> update without altering digest.
    doc_plain = {
        "supplements": {
            "items": [
                {
                    "id": "sup-extra",
                    "presetId": "creatine",
                    "name": "Creatine",
                    "dose": 5,
                    "unit": "g",
                    "kind": "performance",
                    "startedOn": "2026-11-01",
                    "addedOn": "2026-11-01",
                }
            ]
        }
    }
    doc_extra = {
        "supplements": {
            "items": [
                {
                    **doc_plain["supplements"]["items"][0],
                    "futureField": {"brand": "X", "scoops": 2},
                }
            ]
        }
    }
    assert cw.supplements_digest(doc_plain) == cw.supplements_digest(doc_extra)
    encoded_item = cw._encode_supplement_item(cw.parse_supplements(doc_extra)[0])
    assert encoded_item["futureField"] == {"brand": "X", "scoops": 2}


def test_bilingual_preview_display_name_immutable_preset_and_missing_catalog_fallback(tmp_path):
    today = dt.date.today().isoformat()
    earlier = (dt.date.today() - dt.timedelta(days=10)).isoformat()
    state = {
        "unit": "kg",
        "routines": {},
        "supplements": {
            "items": [
                {
                    "id": "sup-1",
                    "presetId": "creatine",
                    "name": "Creatine",
                    "dose": 5,
                    "unit": "g",
                    "kind": "performance",
                    "startedOn": earlier,
                    "addedOn": earlier,
                    "futureTag": "keep-me",
                }
            ]
        },
    }
    built_zh = cw.build_web_coach_context(state, today=today, timezone="UTC", lang="zh")
    creatine_zh = ai.supplement_preset("creatine")["zh"]
    whey_zh = ai.supplement_preset("whey_protein")["zh"]

    # Adding a supplement via ZH alias auto-infers presetId and sets localized displayName.
    add_preview = cw.preview_coach_ops(
        state,
        [
            {
                "type": "set_supplement",
                "name": "\u86cb\u767d\u8cea",
                "dose": 30,
                "unit": "g",
                "kind": "macro",
                "kcal": 120,
                "protein": 24,
            }
        ],
        snapshot=built_zh["context"],
        today=today,
        lang="zh",
        supplement_id_gen=lambda: "sup-whey",
    )
    add_chg = add_preview["supplementsDiff"]["changes"][0]
    assert add_chg["after"]["presetId"] == "whey_protein"
    assert add_chg["displayName"] == whey_zh

    # Updating an existing preset item preserves futureTag and localizes displayName.
    upd_preview = cw.preview_coach_ops(
        state,
        [
            {
                "type": "set_supplement",
                "id": "sup-1",
                "presetId": "creatine",
                "name": "Creatine",
                "kind": "performance",
                "note": "Daily",
            }
        ],
        snapshot=built_zh["context"],
        today=today,
        lang="zh",
    )
    upd_chg = upd_preview["supplementsDiff"]["changes"][0]
    assert upd_chg["displayName"] == creatine_zh
    assert upd_chg["after"]["futureTag"] == "keep-me"

    # Switching presetId on an existing id is rejected (R5).
    with pytest.raises(ai.AIBadRequestError) as exc_info:
        cw.preview_coach_ops(
            state,
            [
                {
                    "type": "set_supplement",
                    "id": "sup-1",
                    "presetId": "beta_alanine",
                    "name": "Beta-alanine",
                    "kind": "performance",
                }
            ],
            snapshot=built_zh["context"],
            today=today,
            lang="zh",
        )
    assert exc_info.value.code == "invalid_supplement"

    # Missing catalog file at runtime degrades gracefully without crashing or hard-rejecting presetId (R9).
    orig_path = ai.SUPPLEMENT_CATALOG_PATH
    try:
        ai.reload_supplement_catalog(tmp_path / "missing-supplements-catalog.json")
        assert not ai.supplement_catalog_loaded()
        assert ai.supplement_catalog() == ()
        ok, code, detail = ai.validate_coach_ops_semantic(
            [{"type": "set_supplement", "presetId": "creatine", "name": "Creatine", "kind": "performance"}],
            {
                "today": today,
                "mode": "week",
                "days": [],
                "routineAliases": [],
                "exerciseAliases": [],
                "supplements": [],
            },
        )
        assert ok, f"Expected graceful fallback when catalog missing, got {code}: {detail}"
    finally:
        ai.reload_supplement_catalog(orig_path)
        assert ai.supplement_catalog_loaded()


