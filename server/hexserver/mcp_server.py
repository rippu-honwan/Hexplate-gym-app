"""The MCP server: lets an AI assistant (Claude Code, Claude Desktop) read your training data,
and optionally (when HEXPLATE_MCP_WRITE=1) propose and commit validated writes through the
Hexplate server HTTP API (POST /api/mcp/write).

Runs over stdio, started by the assistant (`python -m hexserver mcp`, see the repo's .mcp.json).
Read-only twice over: the local SQLite database is always opened with `mode=ro`, and an authorizer
allows reads and functions only, so not even `ATTACH` (which could write another file) gets through.
Write tools never open or write to local SQLite; they act strictly as a thin HTTP client.
"""
from __future__ import annotations

import datetime as dt
import ipaddress
import json
import os
import sqlite3
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable

from mcp.server import MCPServer
from mcp.types import ToolAnnotations

from .queries import WORK, e1rm, name_of, sessions

ROWS = 500
SECONDS = 5
MAX_RESPONSE_BYTES = 512 * 1024
TAILSCALE_CGNAT = ipaddress.ip_network("100.64.0.0/10")

SCHEMA = """Tables (SQLite). Weights are in the profile's unit (kg unless `unit` says lb); *_ms are
milliseconds since 1970; dates are YYYY-MM-DD.
- workouts(id, date, start_ms, end_ms, name, routine_id, volume, body_weight, session_effort)
- sets(workout_id, entry_idx, set_idx, exercise_id, weight, reps, done, warmup, rir, hr, at_ms,
  started_at_ms, checked, raw) - one row per set; `raw` is the set's JSON as the app stored it.
  Working sets: done = 1 AND warmup = 0. `rir` = reps in reserve; observable effort tags are read
  via json_extract(raw, '$.stop') ('easy', 'slowed', 'limit', 'pain').
- bodyweight(date, time, weight)
- motion_files(name, recorded_at, exercise, set_no, kind, bytes, received_at) - the watch's motion
  CSVs; set recordings have kind NULL (other kinds: hr, watchlog, synclog).
- documents(rev, wid, ts, received_at) - metadata for synced copies.
SQL functions: exname(exercise_id) -> the exercise's name; e1rm(weight, reps) -> Epley 1RM."""


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuses every HTTP redirect so Bearer tokens are never forwarded and POST never downgrades."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ValueError(f"HTTP redirect ({code}) is not permitted for MCP write requests.")


def validate_server_url(raw_url: str) -> str:
    """Allows https:// anywhere, and plain http:// ONLY on localhost, loopback, or Tailscale."""
    if not isinstance(raw_url, str) or not raw_url.strip():
        raise ValueError("HEXPLATE_SERVER_URL is not configured.")
    parsed = urllib.parse.urlparse(raw_url.strip())
    scheme = parsed.scheme.lower()
    if scheme not in ("https", "http"):
        raise ValueError("HEXPLATE_SERVER_URL must use https:// (or http:// on localhost/Tailscale).")
    if parsed.username or parsed.password:
        raise ValueError("HEXPLATE_SERVER_URL must not contain embedded credentials.")
    if parsed.query or parsed.fragment:
        raise ValueError("HEXPLATE_SERVER_URL must not contain query parameters or fragments.")
    host = (parsed.hostname or "").lower()
    if not host:
        raise ValueError("HEXPLATE_SERVER_URL must include a hostname.")

    if scheme == "http":
        allowed_plain = False
        if host == "localhost" or host.endswith(".ts.net"):
            allowed_plain = True
        else:
            try:
                ip = ipaddress.ip_address(host)
                if ip.is_loopback or (isinstance(ip, ipaddress.IPv4Address) and ip in TAILSCALE_CGNAT):
                    allowed_plain = True
            except ValueError:
                allowed_plain = False
        if not allowed_plain:
            raise ValueError(
                "Plain http:// is only allowed for localhost, 127.0.0.0/8, ::1, 100.64.0.0/10, or *.ts.net; use https://."
            )

    base = f"{scheme}://{parsed.netloc}{parsed.path.rstrip('/')}"
    return base


def post_mcp_write(
    payload: dict[str, Any],
    *,
    server_url: str | None = None,
    token: str | None = None,
    timeout: float = 15.0,
) -> dict[str, Any]:
    """Sends a hardened, non-redirecting POST /api/mcp/write request to the Hexplate server."""
    raw_url = server_url if server_url is not None else os.environ.get("HEXPLATE_SERVER_URL", "")
    raw_token = token if token is not None else os.environ.get("HEXPLATE_API_TOKEN", "")
    try:
        base_url = validate_server_url(raw_url)
    except ValueError as e:
        return {"error": str(e)}
    tok = raw_token.strip() if isinstance(raw_token, str) else ""
    if not tok:
        return {"error": "HEXPLATE_API_TOKEN is not configured."}

    endpoint = f"{base_url}/api/mcp/write"
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        endpoint,
        data=data,
        method="POST",
        headers={
            "Authorization": f"Bearer {tok}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    opener = urllib.request.build_opener(_NoRedirectHandler())
    try:
        with opener.open(req, timeout=timeout) as resp:
            raw = resp.read(MAX_RESPONSE_BYTES + 1)
            if len(raw) > MAX_RESPONSE_BYTES:
                return {"error": "Server response exceeded maximum allowed size."}
            return json.loads(raw.decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            err_raw = e.read(MAX_RESPONSE_BYTES + 1)
            if len(err_raw) <= MAX_RESPONSE_BYTES:
                parsed = json.loads(err_raw.decode("utf-8"))
                if isinstance(parsed, dict) and isinstance(parsed.get("error"), str):
                    out: dict[str, Any] = {"error": parsed["error"], "status": e.code}
                    for k in ("code", "rev", "wid"):
                        if k in parsed:
                            out[k] = parsed[k]
                    return out
        except Exception:
            pass
        return {"error": f"Server returned HTTP {e.code}.", "status": e.code}
    except ValueError as e:
        return {"error": str(e)}
    except (urllib.error.URLError, OSError, json.JSONDecodeError):
        return {"error": "Failed to reach Hexplate server for write request."}


_READ_ACTIONS = {sqlite3.SQLITE_SELECT, sqlite3.SQLITE_READ, sqlite3.SQLITE_FUNCTION, sqlite3.SQLITE_RECURSIVE}
_DENIED_QUERY_TABLES = {"tokens", "pair_codes", "settings"}


def _base_authorizer(action, arg1, arg2, dbname, source):
    return sqlite3.SQLITE_OK if action in _READ_ACTIONS else sqlite3.SQLITE_DENY


def _restricted_query_authorizer(action, arg1, arg2, dbname, source):
    if action not in _READ_ACTIONS:
        return sqlite3.SQLITE_DENY
    if action == sqlite3.SQLITE_READ:
        table = (arg1 or "").lower()
        col = (arg2 or "").lower()
        if table in _DENIED_QUERY_TABLES:
            return sqlite3.SQLITE_DENY
        if table == "documents" and col == "body":
            return sqlite3.SQLITE_DENY
    return sqlite3.SQLITE_OK


class _MCPConnection(sqlite3.Connection):
    """Internal read-only connection paired with a permanently restricted query connection."""

    _query_db: sqlite3.Connection | None = None

    def close(self) -> None:
        qdb = self._query_db
        self._query_db = None
        if qdb is not None:
            qdb.close()
        super().close()


def connect(folder: Path):
    """Opens two read-only connections: an internal one for typed tools and a permanently restricted
    query connection for `query()` that denies `documents.body`, `tokens`, `pair_codes`, and `settings`."""
    uri = f"{(Path(folder) / 'hexplate.sqlite3').resolve().as_uri()}?mode=ro"
    db = sqlite3.connect(uri, uri=True, check_same_thread=False, factory=_MCPConnection)
    db.set_authorizer(_base_authorizer)

    qdb = sqlite3.connect(uri, uri=True, check_same_thread=False)
    qdb.set_authorizer(_restricted_query_authorizer)

    # Rev-keyed state cache read exclusively through the internal connection so `exname()` works
    # inside `query()` without ever relaxing `qdb`'s restricted authorizer.
    state_cache: list[Any] = [None, None]

    def _cached_latest():
        row = db.execute("SELECT rev FROM documents ORDER BY rev DESC LIMIT 1").fetchone()
        rev = row[0] if row else None
        if rev != state_cache[0]:
            state_cache[0] = rev
            state_cache[1] = latest(db)
        return state_cache[1]

    exname_fn = lambda ex: name_of(ex, _cached_latest())
    for conn in (db, qdb):
        conn.create_function("exname", 1, exname_fn, deterministic=True)
        conn.create_function("e1rm", 2, e1rm, deterministic=True)
    db._query_db = qdb
    return db


def latest(db):
    row = db.execute("SELECT body FROM documents ORDER BY rev DESC LIMIT 1").fetchone()
    return json.loads(row[0]) if row else None


def query(db, sql: str):
    """Runs one read-only statement on the restricted query connection: {columns, rows, truncated}, or {error}."""
    qdb = getattr(db, "_query_db", None)
    if qdb is None:
        return {"error": "query connection is not initialized"}
    deadline = time.monotonic() + SECONDS
    qdb.set_progress_handler(lambda: time.monotonic() > deadline, 10_000)
    try:
        cur = qdb.execute(sql)
        rows = cur.fetchmany(ROWS + 1)
    except sqlite3.Error as e:
        return {"error": str(e) if time.monotonic() <= deadline else f"stopped after {SECONDS} s"}
    finally:
        qdb.set_progress_handler(None, 0)
    return {"columns": [c[0] for c in cur.description or []], "rows": [list(r) for r in rows[:ROWS]], "truncated": len(rows) > ROWS}


def summary(db):
    state = latest(db)
    n, first, last = db.execute("SELECT COUNT(*), MIN(date), MAX(date) FROM workouts").fetchone()
    monday = (dt.date.today() - dt.timedelta(days=dt.date.today().weekday())).isoformat()
    recent = [{"date": d, "name": nm, "volume": v, "minutes": round((e - s) / 60000) if s and e and e > s else None,
               "working_sets": db.execute("SELECT COUNT(*) FROM sets WHERE workout_id = ? AND done AND NOT warmup", (wid,)).fetchone()[0]}
              for wid, d, nm, v, s, e in db.execute(
                  "SELECT id, date, name, volume, start_ms, end_ms FROM workouts ORDER BY date DESC, start_ms DESC LIMIT 5")]
    bw = db.execute("SELECT date, weight FROM bodyweight ORDER BY date DESC, time DESC LIMIT 1").fetchone()
    return {
        "unit": (state or {}).get("unit", "kg"),
        "workouts": n, "first_date": first, "last_date": last,
        "this_week": db.execute("SELECT COUNT(*), COALESCE(SUM(volume), 0) FROM workouts WHERE date >= ?", (monday,)).fetchone(),
        "recent_workouts": recent,
        "body_weight": {"date": bw[0], "weight": bw[1]} if bw else None,
        "motion_sets_recorded": db.execute("SELECT COUNT(*) FROM motion_files WHERE kind IS NULL").fetchone()[0],
    }


def exercise_history(db, name: str, limit: int = 20):
    state = latest(db)
    trained = [ex for ex, in db.execute(f"SELECT DISTINCT s.exercise_id FROM sets s WHERE {WORK}")]
    words = name.lower().split()
    # Every word found in the name; whole-word matches first ("lat" before "lateral"), then the shortest name.
    exact = lambda ex: sum(w in name_of(ex, state).lower().split() for w in words)
    hits = sorted((ex for ex in trained if all(w in name_of(ex, state).lower() for w in words)),
                  key=lambda ex: (-exact(ex), len(name_of(ex, state))))
    if not hits:
        return {"error": f"No trained exercise matches '{name}'.", "trained": sorted(name_of(ex, state) for ex in trained)}
    ex = hits[0]
    rows = sessions(db, ex)[-limit:]
    return {
        "exercise": name_of(ex, state), "exercise_id": ex, "other_matches": [name_of(h, state) for h in hits[1:]],
        "sessions": [{"date": d.isoformat(), "best_e1rm": round(b, 1), "best_set": {"weight": w, "reps": r}, "working_sets": n, "volume": v}
                     for d, b, w, r, n, v in rows],
    }


def routines(db, include_archived: bool = False):
    """The saved routines from the latest document: each exercise's planned sets, reps, weight and rest."""
    state = latest(db) or {}
    valid_folders = {
        f["id"].strip()
        for f in (state.get("routineFolders") or [])
        if isinstance(f, dict) and isinstance(f.get("id"), str) and f["id"].strip()
    }
    out = []
    for r in state.get("routines") or []:
        if not isinstance(r, dict) or r.get("aiClone") is True:
            continue
        is_archived = r.get("archived") is True
        if is_archived and not include_archived:
            continue
        exercises = []
        for e in r.get("ex") or []:
            if not isinstance(e, dict):
                continue
            plan = {k: e[k] for k in ("sets", "reps", "repsMin", "repsMax", "weight", "sec", "min", "restSec", "mode", "side", "sg", "sgRest", "note") if e.get(k) not in (None, "")}
            exercises.append({"exercise": name_of(e.get("id"), state), "exercise_id": e.get("id"), **plan})
        item: dict[str, Any] = {"id": r.get("id"), "name": r.get("name"), "exercises": exercises}
        fid = r.get("folderId")
        if isinstance(fid, str) and fid in valid_folders:
            item["folder_id"] = fid
        if is_archived:
            item["archived"] = True
        out.append(item)
    return {"unit": state.get("unit", "kg"), "routines": out}


def build(
    folder: Path,
    write_client: Callable[[dict[str, Any]], dict[str, Any]] | None = None,
) -> MCPServer:
    db_cache: list[sqlite3.Connection] = []

    def _db() -> sqlite3.Connection:
        if not db_cache:
            db_cache.append(connect(folder))
        return db_cache[0]

    write_enabled = os.environ.get("HEXPLATE_MCP_WRITE") == "1"
    instructions = (
        "Read-only access to one person's Hexplate workout log: workouts, sets, "
        "body weight and the Apple Watch rep counter's recordings. Start with `summary`; use `query` for anything else."
    )
    if write_enabled:
        instructions += (
            " Write tools are enabled via the Hexplate HTTP server: ALWAYS call a write tool with `dry_run=True` first "
            "to preview the diff and obtain `base_rev` and `base_wid`, then pass both back with `dry_run=False` to commit."
        )

    server = MCPServer("hexplate", instructions=instructions)
    ro = ToolAnnotations(readOnlyHint=True, idempotentHint=True, openWorldHint=False)

    @server.tool(annotations=ro)
    def get_summary() -> dict:
        """Totals, the last five workouts, this week (count, volume), latest body weight."""
        return summary(_db())

    @server.tool(annotations=ro)
    def get_exercise_history(name: str, limit: int = 20) -> dict:
        """One exercise's sessions, oldest first: best set, estimated 1RM (Epley), working sets, volume.
        `name` is matched by words, e.g. "lat pulldown"."""
        return exercise_history(_db(), name, limit)

    @server.tool(annotations=ro)
    def get_routines(include_archived: bool = False) -> dict:
        """The saved routines (the plan): each exercise with its planned sets, reps (or a repsMin–repsMax
        range), weight, hold seconds (`sec`), cardio minutes (`min`), restSec and the lifter's note.
        With `side: true` each side is logged on its own: reps are the total of both sides, weight is per side.
        Neighbours with the same `sg` are a superset."""
        return routines(_db(), include_archived=include_archived)

    @server.tool(annotations=ro)
    def get_schema() -> str:
        """The tables and columns `query` can read, units, and the SQL helper functions."""
        return SCHEMA

    @server.tool(annotations=ro)
    def run_query(sql: str) -> dict:
        """One read-only SQLite SELECT (500 rows at most, 5 s). Call get_schema first.
        exname(exercise_id) and e1rm(weight, reps) are available."""
        return query(_db(), sql)

    if write_enabled:
        sender = write_client or post_mcp_write
        w_additive = ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=False, openWorldHint=True)
        w_mutating = ToolAnnotations(readOnlyHint=False, destructiveHint=True, idempotentHint=False, openWorldHint=True)

        @server.tool(annotations=w_additive)
        def create_routine(
            name: str,
            exercises: list[dict[str, Any]],
            today: str,
            timezone: str,
            emoji: str = "figureStrength",
            folder_id: str | None = None,
            dry_run: bool = True,
            base_rev: int | None = None,
            base_wid: str | None = None,
        ) -> dict:
            """Create a new workout routine via the Hexplate server.
            Call with dry_run=True first to preview and receive base_rev and base_wid,
            then call again with dry_run=False and those exact base_rev and base_wid."""
            params: dict[str, Any] = {"name": name, "exercises": exercises, "emoji": emoji}
            if folder_id is not None:
                params["folder_id"] = folder_id
            return sender({
                "action": "create_routine",
                "params": params,
                "today": today,
                "timezone": timezone,
                "dry_run": dry_run,
                "base_rev": base_rev,
                "base_wid": base_wid,
            })

        @server.tool(annotations=w_mutating)
        def update_routine(
            routine_id: str,
            today: str,
            timezone: str,
            name: str | None = None,
            exercises: list[dict[str, Any]] | None = None,
            emoji: str | None = None,
            folder_id: str | None = None,
            archived: bool | None = None,
            dry_run: bool = True,
            base_rev: int | None = None,
            base_wid: str | None = None,
        ) -> dict:
            """Update an existing routine (name, exercises, emoji, folder_id, or archived) via the Hexplate server.
            `exercises` replaces the whole list. `side` (true: log each side on its own, reps are the total of both)
            and supersets stay as they were for exercises that remain, unless `side` is given.
            Pass folder_id="" to move a routine back to Unfiled. Always preview with dry_run=True first,
            then commit with dry_run=False using the returned base_rev and base_wid."""
            params: dict[str, Any] = {"routine_id": routine_id}
            if name is not None:
                params["name"] = name
            if exercises is not None:
                params["exercises"] = exercises
            if emoji is not None:
                params["emoji"] = emoji
            if folder_id is not None:
                params["folder_id"] = folder_id
            if archived is not None:
                params["archived"] = archived
            return sender({
                "action": "update_routine",
                "params": params,
                "today": today,
                "timezone": timezone,
                "dry_run": dry_run,
                "base_rev": base_rev,
                "base_wid": base_wid,
            })

        @server.tool(annotations=w_additive)
        def log_workout(
            date: str,
            unit: str,
            entries: list[dict[str, Any]],
            today: str,
            timezone: str,
            name: str | None = None,
            routine_id: str | None = None,
            duration_min: float = 45,
            bodyweight: float | None = None,
            note: str | None = None,
            dry_run: bool = True,
            base_rev: int | None = None,
            base_wid: str | None = None,
        ) -> dict:
            """Log a completed workout session via the Hexplate server.
            `unit` must be 'kg' or 'lb'; weights are converted to the profile's global unit.
            Always preview with dry_run=True first, then commit with dry_run=False plus base_rev and base_wid."""
            params: dict[str, Any] = {
                "date": date,
                "unit": unit,
                "entries": entries,
                "duration_min": duration_min,
            }
            if name is not None:
                params["name"] = name
            if routine_id is not None:
                params["routine_id"] = routine_id
            if bodyweight is not None:
                params["bodyweight"] = bodyweight
            if note is not None:
                params["note"] = note
            return sender({
                "action": "log_workout",
                "params": params,
                "today": today,
                "timezone": timezone,
                "dry_run": dry_run,
                "base_rev": base_rev,
                "base_wid": base_wid,
            })

        @server.tool(annotations=w_mutating)
        def update_schedule(
            today: str,
            timezone: str,
            week: dict[str, list[str]] | None = None,
            day_plan: dict[str, str | None] | None = None,
            rotation_sequence: list[str] | None = None,
            dry_run: bool = True,
            base_rev: int | None = None,
            base_wid: str | None = None,
        ) -> dict:
            """Update weekly schedule, date overrides, or rotation sequence via the Hexplate server.
            Always preview with dry_run=True first, then commit with dry_run=False plus base_rev and base_wid."""
            params: dict[str, Any] = {}
            if week is not None:
                params["week"] = week
            if day_plan is not None:
                params["day_plan"] = day_plan
            if rotation_sequence is not None:
                params["rotation_sequence"] = rotation_sequence
            return sender({
                "action": "update_schedule",
                "params": params,
                "today": today,
                "timezone": timezone,
                "dry_run": dry_run,
                "base_rev": base_rev,
                "base_wid": base_wid,
            })

    return server
