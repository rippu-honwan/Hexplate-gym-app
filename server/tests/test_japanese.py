"""Japanese across the server: language resolution, dashboard strings and endpoints, exercise and
supplement names, AI prompt language, and `nameJa` round trips. Japanese text is written as escapes
(or read from the bundled tables) so this file stays English-only."""
from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from hexserver import ai, coach_web as cw, i18n
from tests.test_analytics_api import SAME, app, env_clean  # noqa: F401  (fixtures)

CURCUMIN_JA = "\u30af\u30eb\u30af\u30df\u30f3"


def test_lang_of_maps_tags_to_codes():
    assert [i18n.lang_of(t) for t in ("ja", "ja-JP", "zh-TW", "zh-Hant", "en-GB", "fr", "", None)] == [
        "ja", "ja", "zh", "zh", "en", "en", "en", "en"]


def test_exercise_names_and_measures_in_japanese():
    token = i18n.LANG.set("ja")
    try:
        ja_name = i18n.exercise_names("ja")["0025"]
        assert i18n.exercise("0025", "Barbell Bench Press", {}) == f"{ja_name} (Barbell Bench Press)"
        assert i18n.exercise("0025", "Barbell Bench Press", {"enParens": {"ja": False}}) == ja_name
        assert i18n.exercise("0025", "Barbell Bench Press", {"enOnly": {"ja": True}}) == "Barbell Bench Press"
        # The Chinese choice does not leak into Japanese.
        assert i18n.exercise("0025", "Barbell Bench Press", {"enOnly": {"zh-TW": True}}) != "Barbell Bench Press"
        assert i18n.tm("Waist") == i18n.MEASURE_JA["Waist"]
        assert i18n.t("Workouts") == i18n.JA["Workouts"]
    finally:
        i18n.LANG.reset(token)


def test_muscle_names_come_from_the_app_japanese_strings():
    token = i18n.LANG.set("ja")
    try:
        ja = i18n.app_strings("ja")
        assert ja and set(ja) == set(i18n.app_strings("zh"))
        assert i18n.t("Hamstrings") == ja["Hamstrings"] != "Hamstrings"
    finally:
        i18n.LANG.reset(token)


def test_dashboard_language_endpoints_accept_japanese(app):  # noqa: F811
    c = TestClient(app)
    boot = c.get("/analytics/api/bootstrap", headers={"Accept-Language": "ja-JP,ja;q=0.9,en;q=0.8"}).json()
    assert boot["lang"] == "ja"
    assert boot["strings"]["Overview"] == i18n.DASHBOARD_JA["Overview"]
    assert [o["code"] for o in boot["languages"]] == ["en", "zh", "ja"]

    r = c.get("/analytics/api/i18n/ja")
    assert r.status_code == 200 and r.json()["strings"] == i18n.dashboard_strings("ja")
    assert c.get("/analytics/api/i18n/fr").status_code == 400

    r = c.post("/analytics/api/settings/lang", headers=SAME, json={"lang": "ja"})
    assert r.status_code == 200 and r.json()["lang"] == "ja"
    assert app.state.store.setting("lang") == "ja"
    assert c.get("/analytics/api/bootstrap").json()["lang"] == "ja"  # saved choice beats the header
    assert c.post("/analytics/api/settings/lang", headers=SAME, json={"lang": "fr"}).status_code == 400


@pytest.mark.parametrize("lang, expected", [("en", "English"), ("zh", "Traditional Chinese"), ("zh-Hant", "Traditional Chinese"),
                                            ("ja", "Japanese"), ("ja-JP", "Japanese"), (None, "Traditional Chinese")])
def test_ai_prompts_write_in_the_app_language(lang, expected):
    assert ai.output_language(lang) == expected
    meal = ai.build_meal_messages(lang=lang)
    assert f"Write meal and item names in {expected}." in meal[0]["content"]
    coach = ai.build_coach_messages(message="How is my week?", context={}, lang=lang)
    assert f"Write answer and any op reason in {expected}." in coach[0]["content"]


def test_supplement_names_resolve_in_japanese():
    creatine = ai.supplement_preset("creatine")
    assert creatine["ja"]
    assert ai.match_supplement_preset(creatine["ja"])["id"] == "creatine"
    assert ai.supplement_display_name({"presetId": "creatine", "name": creatine["en"]}, "ja-JP") == creatine["ja"]
    custom = {"name": "Curcumin", "nameEn": "Curcumin", "nameJa": CURCUMIN_JA}
    assert ai.supplement_display_name(custom, "ja") == CURCUMIN_JA
    assert ai.supplement_display_name(custom, "en") == "Curcumin"
    assert ai.supplement_conflicts_with_active(
        [{"id": "a", "name": "x", "nameJa": CURCUMIN_JA, "active": True}],
        excluding_id=None, preset_id=None, name="Turmeric", name_ja=CURCUMIN_JA)


def test_name_ja_round_trips_and_digests_only_when_set():
    base = {"id": "sup-00000001", "name": "Curcumin", "nameEn": "Curcumin", "kind": "other",
            "startedOn": "2026-11-10", "addedOn": "2026-11-10"}
    plain = {"supplements": {"items": [dict(base)]}}
    with_ja = {"supplements": {"items": [dict(base, nameJa=CURCUMIN_JA)]}}
    assert cw.parse_supplements(with_ja)[0]["nameJa"] == CURCUMIN_JA
    assert cw.parse_supplements(plain)[0]["nameJa"] is None
    assert cw.supplements_digest(plain) != cw.supplements_digest(with_ja)
    assert cw.supplements_digest(plain) == cw.supplements_digest({"supplements": {"items": [dict(base, nameJa=None)]}})
