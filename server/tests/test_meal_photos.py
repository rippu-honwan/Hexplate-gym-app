"""Meal photos from the phone: PUT/GET /api/meal-photos, their bounds, and their backup copy."""
import collections

import pytest
from fastapi.testclient import TestClient
from starlette.requests import Request

from hexserver import app as app_module
from hexserver.app import MEAL_PHOTO_DIR_CAP_BYTES, MEAL_PHOTO_FREE_FLOOR_BYTES, MEAL_PHOTO_MAX_BYTES

JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 1000 + b"\xff\xd9"
CT = {"Content-Type": "image/jpeg"}


def leftovers(store):
    """Anything in the photo folder that is not a finished `<id>.jpg` (temp files)."""
    return [p.name for p in store.meal_photos_dir.iterdir() if not p.name.endswith(".jpg") or p.name.startswith(".")]


@pytest.fixture
def stream_reads(monkeypatch):
    """Counts how often a handler starts reading a request body."""
    calls = []
    original = Request.stream

    def spy(self):
        calls.append(self.url.path)
        return original(self)

    monkeypatch.setattr(Request, "stream", spy)
    return calls


def test_upload_list_and_idempotent_no_overwrite(phone):
    store = phone.app.state.store
    r = phone.put("/api/meal-photos/abc_DEF-123", content=JPEG, headers=CT)
    assert r.status_code == 200 and r.json() == {"ok": True, "id": "abc_DEF-123", "bytes": len(JPEG)}
    assert store.meal_photo_path("abc_DEF-123").read_bytes() == JPEG

    # The same id again: kept as it is, never overwritten.
    other = b"\xff\xd8\xff\xdb" + b"\x01" * 50
    r = phone.put("/api/meal-photos/abc_DEF-123", content=other, headers={"Content-Type": "IMAGE/JPEG; charset=binary"})
    assert r.status_code == 200 and r.json() == {"ok": True, "id": "abc_DEF-123", "existing": True}
    assert store.meal_photo_path("abc_DEF-123").read_bytes() == JPEG

    assert phone.put("/api/meal-photos/zz", content=JPEG, headers=CT).status_code == 200
    assert phone.get("/api/meal-photos").json() == {"ids": ["abc_DEF-123", "zz"]}
    assert leftovers(store) == []


def test_auth_comes_before_any_body_read(phone, stream_reads):
    token = phone.headers.pop("Authorization")
    assert phone.get("/api/meal-photos").status_code == 401
    for headers in ({}, {"Authorization": "Bearer nope"}):
        r = phone.put("/api/meal-photos/abc", content=JPEG, headers={**CT, **headers})
        assert r.status_code == 401
    assert stream_reads == []
    assert phone.app.state.store.list_meal_photo_ids() == []
    # Control: the spy does see a real read, so the empty list above means something.
    assert phone.put("/api/meal-photos/abc", content=JPEG, headers={**CT, "Authorization": token}).status_code == 200
    assert "/api/meal-photos/abc" in stream_reads


@pytest.mark.parametrize("photo_id", ["a" * 65, "bad.id", "sp ace", "%2E%2E", "photo%00x", "caf%C3%A9"])
def test_invalid_ids_are_refused_before_reading(phone, stream_reads, photo_id):
    r = phone.put(f"/api/meal-photos/{photo_id}", content=JPEG, headers=CT)
    assert r.status_code == 400 and r.json() == {"error": "invalid photo id"}
    assert stream_reads == []
    assert list(phone.app.state.store.meal_photos_dir.iterdir()) == []


def test_path_traversal_never_writes_outside(phone, tmp_path):
    for path in ("/api/meal-photos/..%2F..%2Fescape", "/api/meal-photos/%2E%2E%2Fescape"):
        assert phone.put(path, content=JPEG, headers=CT).status_code in (400, 404)
    assert not list(tmp_path.rglob("escape*"))


def test_store_helpers_check_ids_before_joining_paths(client):
    store = client.app.state.store
    assert store.valid_meal_photo_id("A-b_9") and store.meal_photo_path("A-b_9") == store.meal_photos_dir / "A-b_9.jpg"
    for bad in ("", "../x", "x/y", "a" * 65, "abc\n", "x.jpg", None):
        assert not store.valid_meal_photo_id(bad) and store.meal_photo_path(bad) is None
    (store.meal_photos_dir / "ok.jpg").write_bytes(b"12345")
    (store.meal_photos_dir / "not valid.jpg").write_bytes(b"123")
    (store.meal_photos_dir / ".tmp.part").write_bytes(b"1")
    assert store.list_meal_photo_ids() == ["ok"]
    assert store.meal_photos_total_bytes() == 8   # every .jpg counts toward the quota
    (store.meal_photos_dir / "ok.jpg").write_bytes(b"1")
    assert store.meal_photos_total_bytes() == 4   # recomputed, never cached


def test_only_jpeg_bodies(phone, stream_reads):
    for ctype in ("image/png", "application/octet-stream", "text/plain", ""):
        r = phone.put("/api/meal-photos/abc", content=JPEG, headers={"Content-Type": ctype})
        assert r.status_code == 415, ctype
    assert stream_reads == []
    r = phone.put("/api/meal-photos/abc", content=b"\x89PNG\r\n\x1a\n" + b"\x00" * 100, headers=CT)
    assert r.status_code == 400 and r.json() == {"error": "not a JPEG"}
    assert phone.put("/api/meal-photos/abc", content=b"", headers=CT).status_code == 400
    assert phone.app.state.store.list_meal_photo_ids() == []


def test_declared_size_over_the_cap_is_refused_before_reading(phone, stream_reads):
    for length in (str(MEAL_PHOTO_MAX_BYTES + 1), "-1", "abc"):
        r = phone.put("/api/meal-photos/abc", content=JPEG, headers={**CT, "Content-Length": length})
        assert r.status_code == 413, length
    assert stream_reads == []


def test_streamed_body_over_the_cap_is_refused(phone):
    def chunks():
        yield JPEG[:3]
        for _ in range(MEAL_PHOTO_MAX_BYTES // 65_536 + 2):
            yield b"\x00" * 65_536

    r = phone.put("/api/meal-photos/big", content=chunks(), headers=CT)   # chunked: no Content-Length
    assert r.status_code == 413
    store = phone.app.state.store
    assert store.list_meal_photo_ids() == [] and leftovers(store) == []

    exact = JPEG[:3] + b"\x00" * (MEAL_PHOTO_MAX_BYTES - 3)
    assert phone.put("/api/meal-photos/exact", content=exact, headers=CT).status_code == 200


def test_directory_cap_and_free_space_floor(phone, monkeypatch):
    store = phone.app.state.store
    monkeypatch.setattr(store, "meal_photos_total_bytes", lambda: MEAL_PHOTO_DIR_CAP_BYTES - len(JPEG) + 1)
    r = phone.put("/api/meal-photos/full", content=JPEG, headers=CT)
    assert r.status_code == 507
    monkeypatch.setattr(store, "meal_photos_total_bytes", lambda: MEAL_PHOTO_DIR_CAP_BYTES - len(JPEG))
    assert phone.put("/api/meal-photos/fits", content=JPEG, headers=CT).status_code == 200

    usage = collections.namedtuple("usage", "total used free")
    monkeypatch.setattr(app_module.shutil, "disk_usage", lambda _p: usage(10**12, 0, MEAL_PHOTO_FREE_FLOOR_BYTES + len(JPEG) - 1))
    assert phone.put("/api/meal-photos/lowdisk", content=JPEG, headers=CT).status_code == 507
    monkeypatch.setattr(app_module.shutil, "disk_usage", lambda _p: usage(10**12, 0, MEAL_PHOTO_FREE_FLOOR_BYTES + len(JPEG)))
    assert phone.put("/api/meal-photos/justfits", content=JPEG, headers=CT).status_code == 200

    assert store.list_meal_photo_ids() == ["fits", "justfits"]
    assert leftovers(store) == []


def test_write_failure_leaves_no_temp_file(phone, monkeypatch):
    def boom(_src, _dst):
        raise OSError("disk went away")

    monkeypatch.setattr(app_module.os, "replace", boom)
    r = phone.put("/api/meal-photos/abc", content=JPEG, headers=CT)
    assert r.status_code == 500
    store = phone.app.state.store
    assert list(store.meal_photos_dir.iterdir()) == []


def test_backup_copies_each_photo_and_everything_fills_gaps(phone):
    store, backup = phone.app.state.store, phone.app.state.backup
    assert backup.on
    assert phone.put("/api/meal-photos/one", content=JPEG, headers=CT).status_code == 200
    copy = backup.folder / "meal-photos" / "one.jpg"
    assert copy.read_bytes() == JPEG

    assert backup.meal_photo("../one") is False and backup.meal_photo("missing") is False
    assert backup.meal_photo("one") is True

    copy.unlink()
    (store.meal_photos_dir / "two.jpg").write_bytes(JPEG + b"2")
    copied, ok = backup.everything()
    assert ok and copied == 2
    assert copy.read_bytes() == JPEG and (backup.folder / "meal-photos" / "two.jpg").read_bytes() == JPEG + b"2"
    assert not list((backup.folder / "meal-photos").glob("*.part"))
    assert backup.everything() == (0, True)
    assert backup.status()["meal_photos"] == 2


def test_backup_off_skips_the_copy(phone):
    phone.app.state.store.set_setting("backup", "off")
    assert phone.put("/api/meal-photos/one", content=JPEG, headers=CT).status_code == 200
    assert not (phone.app.state.backup.folder / "meal-photos" / "one.jpg").exists()


def test_phone_reaches_meal_photos_over_tailscale(phone):
    token = phone.headers["Authorization"]
    remote = TestClient(phone.app, client=("100.64.0.22", 50001), headers={"Authorization": token})
    assert remote.put("/api/meal-photos/remote1", content=JPEG, headers=CT).status_code == 200
    assert remote.get("/api/meal-photos").json() == {"ids": ["remote1"]}
    stranger = TestClient(phone.app, client=("100.64.0.22", 50001))
    assert stranger.get("/api/meal-photos").status_code == 401
