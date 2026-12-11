"""The HTTP API Hexplate's phone app talks to (app/Hexplate/ServerSync.swift).

The routes (pair, me, data, data/rev, motion) are the contract the app's ServerSync relies on. One user, on your own Mac.

ponytail: handlers are `async` with blocking SQLite calls inside, so requests run one at a time on
the event loop; for one person's phone and dashboard that is plenty, and it keeps the database
single-threaded.
"""
import hashlib
import os
import secrets
import shutil
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse

from . import dashboard, mcp_write
from .ai import MAX_IMAGE_BYTES, AIError, AIService, read_limited_json
from .backup import Backup
from .signing import Signing
from .store import Conflict, Store
from .webhooks import Webhooks

USER = {"id": "me", "name": "Hexplate"}

# Meal photos: one JPEG at most the size the phone sends for an estimate; all of them together at
# most 2 GiB, and never when the disk would drop below 1 GiB free (the OCI VM's disk is small).
MEAL_PHOTO_MAX_BYTES = MAX_IMAGE_BYTES
MEAL_PHOTO_DIR_CAP_BYTES = 2 * 1024 * 1024 * 1024
MEAL_PHOTO_FREE_FLOOR_BYTES = 1 * 1024 * 1024 * 1024
JPEG_MAGIC = b"\xff\xd8\xff"


def create_app(folder: Path | None = None) -> FastAPI:
    store = Store(folder or Path(os.environ.get("HEXPLATE_DATA", Path(__file__).resolve().parents[1] / "data")))
    app = FastAPI(title="Hexplate server", docs_url=None, redoc_url=None)
    app.state.store = store
    app.state.webhooks = webhooks = Webhooks(store.db)
    # A data folder given (the tests) keeps its backup beside it, never in your iCloud Drive.
    app.state.backup = backup = Backup(store, Path(folder) / "backup" if folder else None)
    app.state.signing = Signing(store, derived_dir=Path(folder) / "signing-build" if folder else None)
    app.state.ai = ai_service = AIService(store.folder)

    def err(status, message, **extra):
        return JSONResponse({"error": message, **extra}, status_code=status)

    def bearer_token(req: Request) -> str | None:
        auth = req.headers.get("authorization", "")
        if not auth.startswith("Bearer "):
            return None
        tok = auth[7:].strip()
        return tok if tok and store.token_ok(tok) else None

    def signed_in(req: Request) -> bool:
        return bearer_token(req) is not None

    async def body(req: Request):
        try:
            b = await req.json()
        except ValueError:
            return None
        return b if isinstance(b, dict) else None

    @app.get("/api/health")
    async def health():
        return {"ok": True}

    @app.post("/api/pair/redeem")
    async def redeem(req: Request):
        b = await body(req) or {}
        token = store.redeem(str(b.get("code") or ""))
        if not token:
            return err(400, "invalid or expired code", code="pair-invalid")
        return {"token": token, "user": USER}

    @app.get("/api/me")
    async def me(req: Request):
        # ponytail: tokens do not expire, so there is never a renewed one to hand back.
        return {"user": USER} if signed_in(req) else err(401, "not signed in")

    @app.get("/api/data")
    async def data(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        rev, state = store.current()
        return {"state": state, "rev": rev}

    @app.get("/api/data/rev")
    async def data_rev(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        rev, state = store.current()
        return {"rev": rev, **({"wid": state["_wid"]} if state and state.get("_wid") else {})}

    @app.put("/api/data")
    async def put_data(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        b = await body(req)
        state = (b or {}).get("state")
        # Malformed shapes are refused: no document, nothing of the profile in it, lists that are not lists.
        if not isinstance(state, dict) or not any(k not in ("_rev", "_ts") for k in state):
            return err(400, "state required")
        if any(state.get(k) is not None and not isinstance(state.get(k), list) for k in ("workouts", "routines")):
            return err(400, "invalid state")
        base_rev = b.get("baseRev")
        _, prev = store.current()
        try:
            saved = store.put(state, base_rev if isinstance(base_rev, int) else None, b.get("baseWid"))
        except Conflict as c:
            return err(409, "conflict", rev=c.rev, state=c.state)
        webhooks.dispatch(prev, saved)   # what is new since the last copy, sent in the background
        backup.soon()
        return {"ok": True, "ts": saved.get("_ts"), "rev": saved["_rev"], "wid": saved["_wid"]}

    @app.put("/api/motion")
    async def motion(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        b = await body(req) or {}
        name, csv = b.get("name"), b.get("csv")
        if not isinstance(name, str) or not isinstance(csv, str) or not store.save_motion(name, csv):
            return err(400, "bad motion file")
        # The phone deletes its copy only when this is true: the file is here and in the backup.
        return {"ok": True, "canDelete": backup.can_delete(name)}

    @app.get("/api/ai/status")
    async def ai_status(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        return ai_service.status()

    @app.post("/api/ai/meal")
    async def ai_meal(req: Request):
        # Auth -> config -> limited body read -> estimate (strict order prevents unauthenticated or
        # unconfigured requests from buffering 1.5 MiB uploads).
        token = bearer_token(req)
        if not token:
            return err(401, "not signed in")
        try:
            ai_service.require_configured()
            payload = await read_limited_json(req)
            token_key = hashlib.sha256(token.encode()).hexdigest()[:16]
            return await ai_service.estimate_meal(payload, token_key=token_key)
        except AIError as e:
            headers = {"Retry-After": str(e.retry_after)} if e.retry_after is not None else None
            return JSONResponse({"error": e.message, "code": e.code}, status_code=e.status_code, headers=headers)

    @app.post("/api/ai/coach")
    async def ai_coach(req: Request):
        # Auth -> config -> limited body read -> stateless coach (same DoS guard order as /api/ai/meal).
        token = bearer_token(req)
        if not token:
            return err(401, "not signed in")
        try:
            ai_service.require_configured()
            payload = await read_limited_json(req)
            token_key = hashlib.sha256(token.encode()).hexdigest()[:16]
            return await ai_service.coach(payload, token_key=token_key)
        except AIError as e:
            headers = {"Retry-After": str(e.retry_after)} if e.retry_after is not None else None
            return JSONResponse({"error": e.message, "code": e.code}, status_code=e.status_code, headers=headers)

    @app.post("/api/mcp/write")
    async def api_mcp_write(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        try:
            payload = await read_limited_json(req, max_bytes=mcp_write.MAX_BODY_BYTES)
        except AIError as e:
            return JSONResponse({"error": e.message, "code": e.code}, status_code=e.status_code)
        try:
            return mcp_write.execute_mcp_write(
                store,
                webhooks,
                backup,
                action=payload.get("action"),
                params=payload.get("params"),
                dry_run=payload.get("dry_run", True),
                base_rev=payload.get("base_rev"),
                base_wid=payload.get("base_wid"),
                today=payload.get("today"),
                timezone=payload.get("timezone"),
            )
        except mcp_write.MCPWriteError as e:
            return JSONResponse({"error": e.message, "code": e.code}, status_code=e.status_code)
        except Conflict as c:
            return err(409, "conflict", rev=c.rev, wid=(c.state or {}).get("_wid"))

    # MARK: Meal photos (iPhone -> server, opt-in on the phone; no server-side deletion in v1)

    @app.get("/api/meal-photos")
    async def meal_photo_ids(req: Request):
        if not signed_in(req):
            return err(401, "not signed in")
        return {"ids": store.list_meal_photo_ids()}

    @app.put("/api/meal-photos/{photo_id}")
    async def put_meal_photo(photo_id: str, req: Request):
        # Strict order: auth, id, type, declared size; only then is a byte of the body read.
        if not signed_in(req):
            return err(401, "not signed in")
        dst = store.meal_photo_path(photo_id)
        if dst is None:
            return err(400, "invalid photo id")
        ctype = req.headers.get("content-type", "").split(";", 1)[0].strip().lower()
        if ctype != "image/jpeg":
            return err(415, "image/jpeg body required")
        declared = req.headers.get("content-length")
        if declared is not None:
            if not declared.isdigit() or int(declared) > MEAL_PHOTO_MAX_BYTES:
                return err(413, "photo too large")
        buf = bytearray()
        async for chunk in req.stream():
            buf += chunk
            if len(buf) > MEAL_PHOTO_MAX_BYTES:
                return err(413, "photo too large")
        if not buf.startswith(JPEG_MAGIC):
            return err(400, "not a JPEG")
        if dst.is_file():
            return {"ok": True, "id": photo_id, "existing": True}
        size = len(buf)
        if (store.meal_photos_total_bytes() + size > MEAL_PHOTO_DIR_CAP_BYTES
                or shutil.disk_usage(store.meal_photos_dir).free - size < MEAL_PHOTO_FREE_FLOOR_BYTES):
            return err(507, "meal photo storage is full")
        tmp = dst.with_name(f".{photo_id}.{secrets.token_hex(8)}.part")
        try:
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            try:
                view = memoryview(buf)
                while view:
                    view = view[os.write(fd, view):]
                os.fsync(fd)
            finally:
                os.close(fd)
            os.replace(tmp, dst)
        except BaseException as e:   # never leave a temp file behind, whatever went wrong
            tmp.unlink(missing_ok=True)
            if isinstance(e, OSError):
                return err(500, "could not save photo")
            raise
        if backup.on:
            backup.meal_photo(photo_id)
        return {"ok": True, "id": photo_id, "bytes": size}

    dashboard.install(app, store)
    return app
