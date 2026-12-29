"""The accent colour each client shows, read and set from the web (HexplateCore `Accent`)."""

from fastapi.testclient import TestClient

from hexserver.app import create_app
from hexserver import coach_web as cw


def test_accent_settings_follow_the_document():
    # Not set up by a phone yet: the default, even with an old `accent`.
    assert cw.accent_settings({"accent": "lime"})["web"] == "orange"
    same = {"accent": "sky", "accentSplit": False, "accentWeb": "red"}
    assert [cw.accent_settings(same)[c] for c in ("phone", "watch", "web")] == ["sky", "sky", "sky"]
    split = {**same, "accentSplit": True, "accentWatch": "nope"}
    assert [cw.accent_settings(split)[c] for c in ("phone", "watch", "web")] == ["sky", "sky", "red"]


def test_web_sets_accent(tmp_path):
    app = create_app(tmp_path)
    store = app.state.store
    client = TestClient(app, base_url="http://127.0.0.1:8765")
    csrf = {"Origin": "http://127.0.0.1:8765", "Sec-Fetch-Site": "same-origin"}
    url = "/analytics/api/settings/accent"

    assert client.post(url, json={"split": True}, headers=csrf).json()["code"] == "no-data"
    store.put({"unit": "kg", "workouts": [], "accent": "teal", "accentSplit": False})

    # Same everywhere: any client's pick is the shared one.
    r = client.post(url, json={"client": "web", "id": "violet"}, headers=csrf)
    assert r.status_code == 200 and r.json()["accent"]["phone"] == "violet"
    # Split: the web's own pick, the phone keeps the shared one.
    client.post(url, json={"split": True}, headers=csrf)
    r = client.post(url, json={"client": "web", "id": "gold"}, headers=csrf)
    assert [r.json()["accent"][c] for c in ("phone", "watch", "web")] == ["violet", "violet", "gold"]
    _, state = store.current()
    assert state["accentWeb"] == "gold" and "accentSplit" in state["edited"]
    assert client.get("/analytics/api/bootstrap").json()["accent"]["web"] == "gold"

    for bad in ({"client": "web", "id": "plaid"}, {"client": "tv", "id": "red"}, {"split": "yes"}, {"client": "web"}):
        assert client.post(url, json=bad, headers=csrf).status_code == 400
